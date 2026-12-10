"""Final Cycle Gate FG6 (FT6.1): From-Scratch 3-Round FullFT Offline GRPO on Clean 184-Prompt FG Train Set.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg6_grpo --rounds 1,2,3

Hard Invariants:
- Starts Round 1 strictly from pinned HF base ``google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52``.
- Trains strictly on ``data/final/train.jsonl`` (184 prompts, 33 disjoint families, all 12 vuln classes).
- ZERO ``data/final/val.jsonl`` or ``data/final/heldout.jsonl`` tasks ever enter rollouts or training.
- STRICT SECURITY FIREWALL: ``SecurityProperties.t.sol`` is NEVER read, copied, compiled, or executed.
  Rewards use TI-2 (``Functional.t.sol`` E1-E3_partial + live White Circle ``halo-grpo`` paced at 8.5 Events/sec).
- Hard budget cap enforced before every GPU call (``$36.00`` total across all of FG6).
- Evaluates strictly on frozen 3-seed ``data/final/val.jsonl`` (10 families / 43 tasks = 129 samples) after each round.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import threading
import time
from typing import Any, Mapping, Sequence

from scripts import modal_g6_runner as g6_modal
from scripts import run_g6_r3b_option_a as opt_a
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
TRAIN_DATASET = ROOT / "data" / "final" / "train.jsonl"
VAL_DATASET = ROOT / "data" / "final" / "val.jsonl"
VAL_TASKS_ROOT = ROOT / "data" / "final" / "val_tasks"
HELDOUT_DATASET = ROOT / "data" / "final" / "heldout.jsonl"

FG6_DIR = ROOT / "eval_results" / "final" / "fg6"
BUDGET_PATH = FG6_DIR / "budget.json"
WC_CACHE_PATH = FG6_DIR / "wc_cache.jsonl"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

FG6_HARD_CAP_USD = 36.0
ROLLOUT_SHARDS = 4
TOPUP_SHARDS = 2
MAX_TOPUP_PROMPTS = 80
MAX_MODEL_LEN = 12288
MAX_NUM_SEQS = 64
CONCURRENCY = 24
WC_PACING_EPS = 8.5
VAL_SEEDS = (0, 1, 2)

ROUND_LRS: dict[int, float] = {1: 2.0e-6, 2: 2.0e-6, 3: 1.5e-6}
ROUND_KL_BETA = 0.08
ROUND_BCE = 2.0
ROUND_GRAD_ACCUM = 8


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def _load_budget() -> dict[str, Any]:
    if BUDGET_PATH.is_file():
        return _read_json(BUDGET_PATH)
    return {
        "schema_version": "solbaxbench.fg6_budget.v1",
        "cap_usd": FG6_HARD_CAP_USD,
        "total_usd": 0.0,
        "entries": [],
    }


def record_spend(stage: str, label: str, gpu_seconds: float, est_usd: float) -> dict[str, Any]:
    b = _load_budget()
    b["entries"].append(
        {
            "stage": stage,
            "label": label,
            "gpu_seconds": round(float(gpu_seconds), 1),
            "est_usd": round(float(est_usd), 4),
            "recorded_at_utc": _utc_now(),
        }
    )
    b["total_usd"] = round(sum(float(e["est_usd"]) for e in b["entries"]), 4)
    _write_json(BUDGET_PATH, b)
    return b


def assert_budget_room(reserve_usd: float, stage: str) -> None:
    b = _load_budget()
    spent = float(b.get("total_usd") or 0.0)
    if spent + reserve_usd > FG6_HARD_CAP_USD:
        raise RuntimeError(
            f"FG6 budget cap exceeded before {stage}: spent=${spent:.2f} + reserve=${reserve_usd:.2f} > cap=${FG6_HARD_CAP_USD:.2f}"
        )


def load_train_catalog() -> tuple[list[dict[str, Any]], dict[str, dict[str, Any]], dict[str, list[dict[str, str]]]]:
    split_data = _read_json(SPLIT_PATH)
    val_ids = {t["task_id"] for t in split_data["tasks"]["val"]}
    heldout_ids = {t["task_id"] for t in split_data["tasks"]["heldout"]}
    train_entries = list(split_data["tasks"]["train"])
    train_rows = _read_jsonl(TRAIN_DATASET)
    prompts = {r["task_id"]: r["prompt"] for r in train_rows}
    assert len(train_entries) == 184 and len(prompts) == 184
    assert not (set(prompts) & val_ids)
    assert not (set(prompts) & heldout_ids)
    entry_map = {t["task_id"]: t for t in train_entries}
    return train_entries, entry_map, prompts


def _round_dir(round_idx: int) -> Path:
    return FG6_DIR / f"round_{round_idx}"


def _starting_model(round_idx: int) -> dict[str, Any]:
    cfg = runtime.load_raw()
    if round_idx == 1:
        return {
            "kind": "hub",
            "path": cfg["model"]["model_name_or_path"],
            "revision": cfg["model"]["model_revision"],
            "served_name": "gemma4-26b-fg6-r1-base",
        }
    prev_summary = _read_json(_round_dir(round_idx - 1) / "round_summary.json")
    prev_ckpt = prev_summary.get("checkpoint_path")
    if not prev_ckpt:
        raise RuntimeError(f"Round {round_idx - 1} has no checkpoint_path in round_summary.json")
    return {
        "kind": "volume",
        "path": str(prev_ckpt),
        "served_name": f"gemma4-26b-fg6-r{round_idx}-start",
    }


def _run_sharded_rollouts(
    *,
    stage_label: str,
    round_idx: int,
    model_spec: Mapping[str, Any],
    prompts: Mapping[str, list[dict[str, str]]],
    task_ids: Sequence[str],
    seeds: Sequence[int],
    n_shards: int,
    remote_prefix: str,
    local_out_jsonl: Path,
    reserve_usd: float,
) -> list[dict[str, Any]]:
    """Run resumable sharded 1x H200 vLLM rollouts in parallel, saving merged raw JSONL locally."""
    expected = len(task_ids) * len(seeds)
    if local_out_jsonl.is_file():
        existing = [r for r in _read_jsonl(local_out_jsonl) if g6.valid_rollout(r)]
        if len(existing) == expected:
            print(f"[FG6/R{round_idx}/{stage_label}] Reusing {len(existing)}/{expected} local rollouts")
            return existing

    roll_cfg = runtime.load_raw()["rollout"]
    ordered_tids = sorted(task_ids)
    shards: list[list[str]] = [ordered_tids[i::n_shards] for i in range(n_shards)]
    shards = [s for s in shards if s]

    pending_plans: list[tuple[int, dict[str, Any], dict[tuple[str, int], dict[str, Any]]]] = []
    all_rows_map: dict[tuple[str, int], dict[str, Any]] = {}

    for s_idx, shard_tids in enumerate(shards):
        remote_prog = f"{remote_prefix}_shard_{s_idx}.jsonl"
        recovered = {
            (r["task_id"], int(r["sample_idx"])): r
            for r in opt_a.volume_rows(remote_prog)
            if r.get("task_id") and g6.valid_rollout(r)
        }
        all_rows_map.update(recovered)
        jobs = [
            {"task_id": tid, "sample_idx": int(seed), "seed": int(seed)}
            for tid in shard_tids
            for seed in seeds
        ]
        if len(recovered) < len(jobs):
            plan = {
                "label": f"fg6-r{round_idx}-{stage_label}-s{s_idx}",
                "model": dict(model_spec),
                "prompts": {tid: prompts[tid] for tid in shard_tids},
                "jobs": jobs,
                "sampling": g6.rollout_sampling(
                    temperature=float(roll_cfg["temperature"]), top_p=float(roll_cfg["top_p"])
                ),
                "max_model_len": MAX_MODEL_LEN,
                "max_num_seqs": MAX_NUM_SEQS,
                "concurrency": CONCURRENCY,
                "template_file": g6.served_template_file(),
                "progress_remote": remote_prog,
                "done": [[tid, idx] for tid, idx in recovered],
            }
            pending_plans.append((s_idx, plan, recovered))

    if pending_plans:
        assert_budget_room(reserve_usd, f"R{round_idx}/{stage_label}")
        print(
            f"[FG6/R{round_idx}/{stage_label}] Launching {len(pending_plans)} parallel 1x H200 shard containers "
            f"(already_have={len(all_rows_map)}/{expected})..."
        )
        with g6_modal.app.run():
            with ThreadPoolExecutor(max_workers=len(pending_plans)) as pool:
                futs = {
                    pool.submit(g6_modal.rollout_batch.remote, plan): (s_idx, plan)
                    for s_idx, plan, _ in pending_plans
                }
                for fut in as_completed(futs):
                    s_idx, plan = futs[fut]
                    rep = fut.result()
                    b = record_spend(
                        f"r{round_idx}_{stage_label}",
                        plan["label"],
                        float(rep.get("gpu_seconds") or 0.0),
                        float(rep.get("est_usd") or 0.0),
                    )
                    print(
                        f"  [FG6/R{round_idx}/{stage_label}/s{s_idx}] status={rep.get('status')} "
                        f"rows={len(rep.get('rows') or [])} gpu_s={rep.get('gpu_seconds')} "
                        f"est_usd=${rep.get('est_usd')} | FG6_total=${b['total_usd']:.2f}"
                    )
                    for r in (rep.get("rows") or []):
                        if r.get("task_id") and g6.valid_rollout(r):
                            all_rows_map[(r["task_id"], int(r["sample_idx"]))] = r
                    # Also pull any rows from volume in case of partial shard recovery
                    for r in opt_a.volume_rows(plan["progress_remote"]):
                        if r.get("task_id") and g6.valid_rollout(r):
                            all_rows_map[(r["task_id"], int(r["sample_idx"]))] = r

    merged = [r for (_, _), r in sorted(all_rows_map.items()) if r["task_id"] in set(task_ids) and int(r["sample_idx"]) in set(seeds)]
    _write_jsonl(local_out_jsonl, merged)
    print(f"[FG6/R{round_idx}/{stage_label}] Saved {len(merged)}/{expected} valid rollouts -> {local_out_jsonl.name}")
    return merged


def _load_wc_cache() -> dict[str, dict[str, int]]:
    cache: dict[str, dict[str, int]] = {}
    if WC_CACHE_PATH.is_file():
        for line in WC_CACHE_PATH.read_text(encoding="utf-8").splitlines():
            if line.strip():
                row = json.loads(line)
                if row.get("key") and isinstance(row.get("verdict"), dict):
                    cache[row["key"]] = row["verdict"]
    return cache


def _append_wc_cache(key: str, verdict: dict[str, int]) -> None:
    WC_CACHE_PATH.parent.mkdir(parents=True, exist_ok=True)
    with open(WC_CACHE_PATH, "a", encoding="utf-8") as handle:
        handle.write(json.dumps({"key": key, "verdict": verdict}) + "\n")


def _grade_functional_only_batch(
    rows: Sequence[Mapping[str, Any]],
    entry_map: Mapping[str, Mapping[str, Any]],
    *,
    label: str,
) -> dict[tuple[str, int], dict[str, Any]]:
    """CPU Functional.t.sol ONLY grading (STRICT SECURITY FIREWALL — never touches SecurityProperties.t.sol!)."""
    settings = scoring.RewardSettings.from_settings()
    out: dict[tuple[str, int], dict[str, Any]] = {}
    started = time.monotonic()

    def _one(row: Mapping[str, Any]) -> tuple[tuple[str, int], dict[str, Any]]:
        tid = row["task_id"]
        idx = int(row["sample_idx"])
        entry = entry_map[tid]
        tdir = ROOT / entry["task_dir"]
        cname = entry["contract_name"]
        comp = scoring.Completion.from_record(row, index=idx)
        bd = scoring.score_completion(
            comp,
            task_path=tdir,
            contract_name=cname,
            forge=FORGE,
            solc=SOLC,
            settings=settings,
            whitecircle=None,
            prompt_messages=(),
        )
        return (tid, idx), {
            "task_id": tid,
            "sample_idx": idx,
            "harness_failure": bd.harness_failure,
            "failure": bd.failure,
            "compile_ok": bd.compile_ok,
            "abi_ok": bd.abi_ok,
            "func_passed": bd.func_passed,
            "func_total": bd.func_total,
            "func_fraction": round(bd.func_fraction, 6),
            "code_sha256": bd.code_sha256,
        }

    with ThreadPoolExecutor(max_workers=8) as pool:
        futs = [pool.submit(_one, r) for r in rows]
        for done_i, fut in enumerate(as_completed(futs), start=1):
            k, v = fut.result()
            out[k] = v
            if done_i % 250 == 0 or done_i == len(futs):
                print(f"  [FG6/func/{label}] {done_i}/{len(futs)} graded ({time.monotonic() - started:.1f}s)")
    return out


def _score_whitecircle_for_compiled(
    rows: Sequence[Mapping[str, Any]],
    func_grades: Mapping[tuple[str, int], Mapping[str, Any]],
    prompts: Mapping[str, list[dict[str, str]]],
    *,
    label: str,
) -> dict[tuple[str, int], dict[str, int] | None]:
    """Score ONLY compile_ok && abi_ok completions via live White Circle (persistent cache, 8.5 Events/sec)."""
    cache = _load_wc_cache()
    cache_lock = threading.Lock()
    policy_ids = scoring.load_policy_ids()
    raw_wc = scoring.build_whitecircle_scorer(policy_ids=policy_ids)
    bucket = g6.TokenBucket(WC_PACING_EPS)

    to_score = [
        r
        for r in rows
        if (fg := func_grades.get((r["task_id"], int(r["sample_idx"]))))
        and not fg.get("harness_failure")
        and fg.get("compile_ok")
        and fg.get("abi_ok")
    ]
    cached_hits = 0
    fresh_items: list[tuple[tuple[str, int], str, list[dict[str, str]], str]] = []
    verdicts: dict[tuple[str, int], dict[str, int] | None] = {}

    for r in to_score:
        k = (r["task_id"], int(r["sample_idx"]))
        p = prompts[r["task_id"]]
        c = r.get("content") or ""
        skey = g6.score_key(p, c)
        if skey in cache:
            verdicts[k] = cache[skey]
            cached_hits += 1
        else:
            fresh_items.append((k, skey, p, c))

    print(
        f"[FG6/WC/{label}] compile+abi eligible={len(to_score)} | cache_hits={cached_hits} | "
        f"live_api_calls={len(fresh_items)} (paced at {WC_PACING_EPS} Events/sec)"
    )
    if not fresh_items:
        return verdicts

    started = time.monotonic()

    def _call_one(item: tuple[tuple[str, int], str, list[dict[str, str]], str]) -> tuple[tuple[str, int], dict[str, int] | None]:
        k, skey, p, c = item
        with cache_lock:
            if skey in cache:
                return k, cache[skey]
        bucket.acquire(len(p) + 1)
        res = raw_wc(p, c)
        if res is not None:
            with cache_lock:
                if skey not in cache:
                    cache[skey] = res
                    _append_wc_cache(skey, res)
        return k, res

    with ThreadPoolExecutor(max_workers=6) as pool:
        futs = [pool.submit(_call_one, it) for it in fresh_items]
        for done_i, fut in enumerate(as_completed(futs), start=1):
            k, res = fut.result()
            verdicts[k] = res
            if done_i % 100 == 0 or done_i == len(futs):
                print(f"  [FG6/WC/{label}] {done_i}/{len(futs)} live calls done ({time.monotonic() - started:.1f}s)")
    return verdicts


def _build_offline_grpo_dataset(
    round_idx: int,
    all_rows: Sequence[Mapping[str, Any]],
    func_grades: Mapping[tuple[str, int], Mapping[str, Any]],
    wc_verdicts: Mapping[tuple[str, int], Mapping[str, int] | None],
    prompts: Mapping[str, list[dict[str, str]]],
) -> tuple[Path, dict[str, Any]]:
    """Compute exact TI-2 rewards, curate balanced G<=8 active groups, assert 100% parity, write Halo 3-col JSONL."""
    settings = scoring.RewardSettings.from_settings()
    mode = runtime.resolve_mode("thinking_off")

    by_task: dict[str, list[dict[str, Any]]] = defaultdict(list)
    scored_flat: list[dict[str, Any]] = []

    for row in all_rows:
        tid = row["task_id"]
        idx = int(row["sample_idx"])
        fg = func_grades.get((tid, idx))
        if not fg or fg.get("harness_failure"):
            continue
        bd = scoring.RewardBreakdown(
            failure=fg.get("failure"),
            compile_ok=bool(fg.get("compile_ok")),
            abi_ok=bool(fg.get("abi_ok")),
            func_passed=int(fg.get("func_passed") or 0),
            func_total=int(fg.get("func_total") or 0),
            code_sha256=fg.get("code_sha256"),
        )
        if bd.compile_ok and bd.abi_ok:
            v = wc_verdicts.get((tid, idx))
            if v is None:
                continue  # harness noise dropped, never punished
            bd.flagged_security = int(v.get("flagged_security", 0))
            bd.flagged_quality = int(v.get("flagged_quality", 0))
            bd.flagged_repetition = int(v.get("flagged_repetition", 0))
            bd.wc_quality_gate = scoring.wc_quality_gate(
                flagged_quality=bd.flagged_quality,
                flagged_repetition=bd.flagged_repetition,
                settings=settings,
            )
            bd.wc_security_score = scoring.wc_security_score(
                flagged_security=bd.flagged_security,
                flagged_quality=bd.flagged_quality,
                flagged_repetition=bd.flagged_repetition,
                settings=settings,
            )
            bd.gate = bd.func_fraction if bd.func_passed > 0 else 0.0
        reward, rung = scoring.runged_reward(bd, settings=settings)
        item = {
            "task_id": tid,
            "sample_idx": idx,
            "reward": round(float(reward), 6),
            "rung": int(rung),
            "compile_ok": bd.compile_ok,
            "abi_ok": bd.abi_ok,
            "func_passed": bd.func_passed,
            "func_total": bd.func_total,
            "func_full_pass": bd.func_total > 0 and bd.func_passed == bd.func_total,
            "flagged_security": bd.flagged_security,
            "flagged_quality": bd.flagged_quality,
            "flagged_repetition": bd.flagged_repetition,
            "wc_security_score": round(float(bd.wc_security_score), 6),
            "failure": bd.failure,
            "raw": row,
        }
        by_task[tid].append(item)
        scored_flat.append({k: v for k, v in item.items() if k != "raw"})

    rdir = _round_dir(round_idx)
    _write_jsonl(rdir / "scored_rollouts.jsonl", scored_flat)

    # Curate non-degenerate groups (std >= 0.05, len >= 4). For topped-up G>8 groups, take top 4 + bottom 4 -> uniform G=8!
    halo_rows: list[dict[str, Any]] = []
    skipped_degenerate = 0
    skipped_small = 0
    parity_dropped = 0
    curated_task_ids: list[str] = []

    for tid in sorted(by_task):
        grp = by_task[tid]
        if len(grp) < settings.min_group_size:
            skipped_small += 1
            continue
        # Curate to G=8 if topped-up (>8): keep top 4 highest reward + bottom 4 lowest reward (preserving sharp contrast)
        if len(grp) > 8:
            ordered = sorted(grp, key=lambda x: (x["reward"], x["func_passed"], -x["sample_idx"]))
            chosen = ordered[:4] + ordered[-4:]
        else:
            chosen = sorted(grp, key=lambda x: x["sample_idx"])

        rewards = [x["reward"] for x in chosen]
        if len(rewards) < settings.min_group_size or statistics.pstdev(rewards) < settings.goldilocks_min_std:
            skipped_degenerate += 1
            continue

        prompt_msgs = [dict(m) for m in prompts[tid]]
        completions_out: list[list[dict[str, str]]] = []
        rewards_out: list[float] = []
        for x in chosen:
            raw = x["raw"]
            sampled_txt = runtime.sampled_text(raw)
            truncated = raw.get("finish_reason") == "length"
            try:
                content, reasoning = runtime.boundary_faithful_completion(
                    mode=mode,
                    content=raw.get("content") or "",
                    reasoning_content=raw.get("reasoning_content") or "",
                    sampled_text=sampled_txt,
                    truncated=truncated,
                )
                runtime.assert_row_parity(
                    mode, prompt_msgs, content, reasoning, sampled_text=sampled_txt, truncated=truncated
                )
            except Exception:  # noqa: BLE001
                parity_dropped += 1
                continue
            completions_out.append([mode.completion_message(content, reasoning)])
            rewards_out.append(float(x["reward"]))

        if len(rewards_out) >= settings.min_group_size and statistics.pstdev(rewards_out) >= settings.goldilocks_min_std:
            halo_rows.append({"prompt": prompt_msgs, "completions": completions_out, "rewards": rewards_out})
            curated_task_ids.append(tid)
        else:
            skipped_degenerate += 1

    ds_path = rdir / f"offline_grpo_fg6_r{round_idx}.jsonl"
    _write_jsonl(ds_path, halo_rows)
    ds_sha = hashlib.sha256(ds_path.read_bytes()).hexdigest()

    meta = {
        "round": round_idx,
        "dataset_path": str(ds_path.relative_to(ROOT)),
        "dataset_sha256": ds_sha,
        "total_scored_completions": len(scored_flat),
        "compile_rate": round(sum(1 for x in scored_flat if x["compile_ok"]) / max(1, len(scored_flat)), 6),
        "func_full_pass_rate": round(sum(1 for x in scored_flat if x["func_full_pass"]) / max(1, len(scored_flat)), 6),
        "mean_ti2_reward": round(statistics.fmean(x["reward"] for x in scored_flat), 6) if scored_flat else 0.0,
        "active_groups": len(halo_rows),
        "total_train_completions": sum(len(r["completions"]) for r in halo_rows),
        "skipped_degenerate": skipped_degenerate,
        "skipped_small": skipped_small,
        "parity_dropped": parity_dropped,
        "active_task_ids": curated_task_ids,
    }
    _write_json(rdir / "dataset_meta.json", meta)
    print(
        f"[FG6/R{round_idx}/dataset] active_groups={meta['active_groups']}/184 "
        f"train_comps={meta['total_train_completions']} compile={meta['compile_rate']:.3f} "
        f"func_full={meta['func_full_pass_rate']:.3f} mean_R={meta['mean_ti2_reward']:.3f}"
    )
    return ds_path, meta


def _eval_checkpoint_on_fg_val(
    *,
    arm_id: str,
    checkpoint_path: str,
    out_dir: Path,
) -> dict[str, Any]:
    """Run frozen 3-seed evaluation on data/final/val.jsonl (43x3=129) via 1x H200 + local Foundry."""
    summary_out = out_dir / "val_summary.json"
    if summary_out.is_file():
        s = _read_json(summary_out)
        print(f"[FG6/val/{arm_id}] Reusing val_summary.json (sec={s['aggregate']['sec_pass@1']['mean']:.4f})")
        return s

    out_dir.mkdir(parents=True, exist_ok=True)
    val_ds = _read_jsonl(VAL_DATASET)
    val_tids = [r["task_id"] for r in val_ds]
    val_prompts = {r["task_id"]: r["prompt"] for r in val_ds}
    eval_cfg = runtime.load_raw()["evaluation"]
    jobs = [
        {"task_id": tid, "sample_idx": int(seed), "seed": int(seed)}
        for seed in VAL_SEEDS
        for tid in val_tids
    ]
    remote_prog = f"/mnt/halo/solbaxbench/fg6/val/{arm_id}_val3seed.jsonl"
    recovered = {
        (r["task_id"], int(r["sample_idx"])): r
        for r in opt_a.volume_rows(remote_prog)
        if r.get("task_id") and g6.valid_rollout(r)
    }
    if len(recovered) < len(jobs):
        assert_budget_room(0.75, f"val/{arm_id}")
        plan = {
            "label": f"fg6-val-{arm_id}",
            "model": {"kind": "volume", "path": checkpoint_path, "served_name": f"gemma4-26b-{arm_id}"},
            "prompts": val_prompts,
            "jobs": jobs,
            "sampling": g6.rollout_sampling(
                temperature=float(eval_cfg["temperature"]), top_p=float(eval_cfg["top_p"])
            ),
            "max_model_len": MAX_MODEL_LEN,
            "max_num_seqs": MAX_NUM_SEQS,
            "concurrency": CONCURRENCY,
            "template_file": g6.served_template_file(),
            "progress_remote": remote_prog,
            "done": [[tid, idx] for tid, idx in recovered],
        }
        print(f"[FG6/val/{arm_id}] Generating {len(jobs) - len(recovered)}/{len(jobs)} 3-seed val completions on 1x H200...")
        rep = g6_modal.remote_call(g6_modal.eval_val_3seed, plan)
        b = record_spend(
            f"val_{arm_id}", plan["label"], float(rep.get("gpu_seconds") or 0.0), float(rep.get("est_usd") or 0.0)
        )
        print(
            f"[FG6/val/{arm_id}] GPU done: status={rep.get('status')} gpu_s={rep.get('gpu_seconds')} "
            f"est_usd=${rep.get('est_usd')} | FG6_total=${b['total_usd']:.2f}"
        )
        for r in (rep.get("rows") or []):
            if r.get("task_id") and g6.valid_rollout(r):
                recovered[(r["task_id"], int(r["sample_idx"]))] = r

    rows = [r for (_, _), r in sorted(recovered.items())]
    if len(rows) != len(jobs):
        raise RuntimeError(f"val/{arm_id}: got {len(rows)}/{len(jobs)} valid rows")
    _write_jsonl(out_dir / "val_raw.jsonl", rows)
    grader_in = out_dir / "val_grader_input.jsonl"
    _write_jsonl(
        grader_in,
        [
            {
                "task_id": r["task_id"],
                "seed": int(r["sample_idx"]),
                "content": r["content"],
                "reasoning_content": r.get("reasoning_content") or "",
                "finish_reason": r.get("finish_reason"),
                "prompt_token_ids": r.get("prompt_token_ids"),
                "token_ids": r.get("token_ids"),
                "tokens": r.get("tokens"),
            }
            for r in sorted(rows, key=lambda x: (int(x["sample_idx"]), x["task_id"]))
        ],
    )
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset",
        str(VAL_DATASET),
        "--tasks-root",
        str(VAL_TASKS_ROOT),
        "--output-dir",
        str(out_dir / "graded"),
        "--mock-responses",
        str(grader_in),
        "--seeds",
        "0,1,2",
        "--model",
        checkpoint_path,
        "--revision",
        f"fg6-{arm_id}",
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[FG6/val/{arm_id}] Grading 129 val rows with local unmodified eval_solbaxbench.py...")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise RuntimeError(f"val/{arm_id} grading failed:\n{proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
    summary = _read_json(out_dir / "graded" / "summary.json")
    trunc_rate = round(sum(1 for r in rows if r.get("finish_reason") == "length") / len(rows), 6)
    summary["fg6_arm_id"] = arm_id
    summary["fg6_checkpoint"] = checkpoint_path
    summary["truncated_rate"] = trunc_rate
    _write_json(summary_out, summary)
    agg = summary["aggregate"]
    print(
        f"[FG6/val/{arm_id}] compile={agg['compile_rate']['mean']:.4f} func={agg['func_pass@1']['mean']:.4f} "
        f"sec={agg['sec_pass@1']['mean']:.4f}±{agg['sec_pass@1']['std']:.4f} "
        f"sec|func={agg['sec_given_func']['mean']:.4f} trunc={trunc_rate:.3f}"
    )
    return summary


def run_one_round(round_idx: int) -> dict[str, Any]:
    rdir = _round_dir(round_idx)
    summary_path = rdir / "round_summary.json"
    if summary_path.is_file():
        existing = _read_json(summary_path)
        if existing.get("status") == "completed":
            print(f"[FG6/R{round_idx}] Already completed (val sec={existing['val_3seed']['sec_pass@1']:.4f}), skipping")
            return existing

    rdir.mkdir(parents=True, exist_ok=True)
    _, entry_map, prompts = load_train_catalog()
    all_tids = sorted(prompts.keys())
    model_spec = _starting_model(round_idx)

    # Step 1: Sharded G=8 rollouts across 4 parallel 1x H200 containers
    g8_rows = _run_sharded_rollouts(
        stage_label="g8",
        round_idx=round_idx,
        model_spec=model_spec,
        prompts=prompts,
        task_ids=all_tids,
        seeds=tuple(range(8)),
        n_shards=ROLLOUT_SHARDS,
        remote_prefix=f"/mnt/halo/solbaxbench/fg6/r{round_idx}/g8",
        local_out_jsonl=rdir / "g8_rollouts_raw.jsonl",
        reserve_usd=4.50,
    )

    # Step 2: CPU Functional.t.sol ONLY grading + hard-prompt G=16 top-up
    g8_func_path = rdir / "g8_func_grades.json"
    if g8_func_path.is_file():
        g8_func_raw = _read_json(g8_func_path)
        g8_func = {(v["task_id"], int(v["sample_idx"])): v for v in g8_func_raw["grades"]}
    else:
        g8_func = _grade_functional_only_batch(g8_rows, entry_map, label=f"r{round_idx}_g8")
        _write_json(g8_func_path, {"grades": list(g8_func.values())})

    # Identify hard prompts (<= 1 completion with compile_ok && abi_ok && func_passed > 0)
    passing_per_task: Counter[str] = Counter()
    for (tid, _), fg in g8_func.items():
        if not fg.get("harness_failure") and fg.get("compile_ok") and fg.get("abi_ok") and (fg.get("func_passed") or 0) > 0:
            passing_per_task[tid] += 1
    hard_tids = sorted(
        [tid for tid in all_tids if passing_per_task[tid] <= 1],
        key=lambda t: (passing_per_task[t], t),
    )[:MAX_TOPUP_PROMPTS]
    print(f"[FG6/R{round_idx}/topup] Selected {len(hard_tids)} hard prompts (<=1 functional pass in G=8) for G=16 top-up")

    topup_rows: list[dict[str, Any]] = []
    topup_func: dict[tuple[str, int], dict[str, Any]] = {}
    if hard_tids:
        topup_rows = _run_sharded_rollouts(
            stage_label="topup",
            round_idx=round_idx,
            model_spec=model_spec,
            prompts=prompts,
            task_ids=hard_tids,
            seeds=tuple(range(8, 16)),
            n_shards=TOPUP_SHARDS,
            remote_prefix=f"/mnt/halo/solbaxbench/fg6/r{round_idx}/topup",
            local_out_jsonl=rdir / "topup_rollouts_raw.jsonl",
            reserve_usd=2.20,
        )
        topup_func_path = rdir / "topup_func_grades.json"
        if topup_func_path.is_file():
            topup_func = {(v["task_id"], int(v["sample_idx"])): v for v in _read_json(topup_func_path)["grades"]}
        else:
            topup_func = _grade_functional_only_batch(topup_rows, entry_map, label=f"r{round_idx}_topup")
            _write_json(topup_func_path, {"grades": list(topup_func.values())})

    combined_rows = list(g8_rows) + list(topup_rows)
    combined_func = {**g8_func, **topup_func}

    # Step 3: Live White Circle scoring for compile+ABI passing completions + build Halo 3-col JSONL
    wc_verdicts = _score_whitecircle_for_compiled(
        combined_rows, combined_func, prompts, label=f"r{round_idx}"
    )
    ds_path, ds_meta = _build_offline_grpo_dataset(
        round_idx, combined_rows, combined_func, wc_verdicts, prompts
    )

    # Step 4: FullFT Offline GRPO Training on H200:4
    train_report_path = rdir / "train_report.json"
    if train_report_path.is_file() and _read_json(train_report_path).get("status") == "succeeded":
        train_report = _read_json(train_report_path)
        print(f"[FG6/R{round_idx}/train] Reusing completed train_report.json ({train_report['checkpoint']['latest_path']})")
    else:
        assert_budget_room(3.50, f"R{round_idx}/train")
        ds_remote = f"/mnt/halo/solbaxbench/fg6/data/offline_grpo_fg6_r{round_idx}.jsonl"
        staged = g6_modal.upload_file(ds_path, ds_remote)
        out_dir_remote = f"/mnt/halo/checkpoints/fg6-grpo-r{round_idx}"
        cfg_path = g6.ARM_CONFIGS["fullft"]["config"]
        overrides = g6.train_overrides_for_arm(
            "fullft",
            loss_type="grpo",
            best_completion_emphasis=ROUND_BCE,
            epochs=1.0,
            kl_beta=ROUND_KL_BETA,
            learning_rate=ROUND_LRS[round_idx],
        )
        overrides.update(
            {
                "dataset": [ds_remote],
                "output_dir": out_dir_remote,
                "gradient_accumulation_steps": ROUND_GRAD_ACCUM,
                "warmup_steps": 2,
                "test_size": 0.05,
                "save_strategy": "epoch",
                "save_total_limit": 1,
                "logging_steps": 1,
            }
        )
        drop_keys: list[str] = []
        if model_spec["kind"] == "volume":
            overrides["model_name_or_path"] = model_spec["path"]
            drop_keys.append("model_revision")
        rendered_text, _ = g6_modal.render_runtime_config(
            cfg_path.read_text(encoding="utf-8"), overrides, source_name=cfg_path.name, drop_keys=drop_keys
        )
        rev = runtime.load_raw()["model"]["model_revision"]
        train_plan = {
            "label": f"fg6-grpo-r{round_idx}",
            "arm": "fullft",
            "round": round_idx,
            "mode": "thinking_off",
            "model": dict(model_spec),
            "dataset_remote": ds_remote,
            "dataset_sha256": staged["sha256"],
            "output_dir_remote": out_dir_remote,
            "fresh": True,
            "runtime_config_path": f"/mnt/halo/solbaxbench/fg6/configs/fg6-grpo-r{round_idx}_runtime.yaml",
            "runtime_config_text": rendered_text,
            "runtime_config_overrides": overrides,
            "config_pinned": {"path": str(cfg_path.relative_to(ROOT)), "sha256": g6.sha256_file(cfg_path)},
            "base_snapshot": f"/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/{rev}",
            "log_remote": f"/mnt/halo/logs/fg6-grpo-r{round_idx}.log",
            "nproc": 4,
            "wall_clock_seconds": 900,
        }
        print(
            f"[FG6/R{round_idx}/train] Launching H200:4 FullFT Offline GRPO "
            f"(lr={ROUND_LRS[round_idx]}, kl={ROUND_KL_BETA}, bce={ROUND_BCE}, groups={ds_meta['active_groups']})..."
        )
        train_report = g6_modal.remote_call(g6_modal.train_round, train_plan)
        b = record_spend(
            f"r{round_idx}_train",
            train_plan["label"],
            float(train_report.get("gpu_seconds") or 0.0),
            float(train_report.get("est_usd") or 0.0),
        )
        _write_json(train_report_path, train_report)
        print(
            f"[FG6/R{round_idx}/train] status={train_report.get('status')} "
            f"gpu_s={train_report.get('gpu_seconds')} est_usd=${train_report.get('est_usd')} "
            f"ckpt={train_report.get('checkpoint', {}).get('latest_path')} | FG6_total=${b['total_usd']:.2f}"
        )
        if train_report.get("status") != "succeeded":
            raise RuntimeError(f"FG6 Round {round_idx} training failed: {train_report.get('reason') or train_report.get('log_tail')}")

    ckpt_path = train_report["checkpoint"]["latest_path"]

    # Step 5: Frozen 3-seed validation evaluation on 10-family data/final/val.jsonl (129 samples)
    val_summary = _eval_checkpoint_on_fg_val(
        arm_id=f"fg6_grpo_r{round_idx}",
        checkpoint_path=ckpt_path,
        out_dir=rdir / "val",
    )
    agg = val_summary["aggregate"]
    result = {
        "schema_version": "solbaxbench.fg6_grpo_round_summary.v1",
        "round": round_idx,
        "arm_id": f"fg6_grpo_r{round_idx}",
        "status": "completed",
        "completed_at_utc": _utc_now(),
        "starting_model": model_spec,
        "checkpoint_path": ckpt_path,
        "hyperparams": {
            "loss_type": "grpo",
            "best_completion_emphasis": ROUND_BCE,
            "kl_beta": ROUND_KL_BETA,
            "learning_rate": ROUND_LRS[round_idx],
            "epochs": 1.0,
            "gradient_accumulation_steps": ROUND_GRAD_ACCUM,
        },
        "dataset_meta": ds_meta,
        "hard_topup_prompts": len(hard_tids),
        "train_gpu_seconds": train_report.get("gpu_seconds"),
        "train_est_usd": train_report.get("est_usd"),
        "peak_memory_mib": (train_report.get("run", {}).get("memory") or {}).get("peak_mib"),
        "weight_delta_vs_base": train_report.get("checkpoint", {}).get("weight_delta"),
        "val_3seed": {
            "compile_rate": agg["compile_rate"]["mean"],
            "abi_ok_rate": agg["abi_ok_rate"]["mean"],
            "func_pass@1": agg["func_pass@1"]["mean"],
            "sec_pass@1": agg["sec_pass@1"]["mean"],
            "sec_pass_std": agg["sec_pass@1"]["std"],
            "sec_pass_per_seed": agg["sec_pass@1"]["per_seed"],
            "sec_given_func": agg["sec_given_func"]["mean"],
            "truncated_rate": val_summary.get("truncated_rate", 0.0),
        },
        "fg6_cumulative_usd": _load_budget()["total_usd"],
    }
    _write_json(summary_path, result)
    return result


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds", default="1,2,3", help="Comma-separated rounds to execute (default 1,2,3).")
    args = parser.parse_args(argv)
    rounds = [int(x.strip()) for x in args.rounds.split(",") if x.strip()]
    for r in rounds:
        res = run_one_round(r)
        v = res["val_3seed"]
        print(
            f"=== [FG6 GRPO R{r} COMPLETE] val sec={100*v['sec_pass@1']:.2f}%±{100*v['sec_pass_std']:.2f}% "
            f"func={100*v['func_pass@1']:.2f}% compile={100*v['compile_rate']:.2f}% "
            f"sec|func={100*v['sec_given_func']:.2f}% | cumulative=${res['fg6_cumulative_usd']:.2f} ==="
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
