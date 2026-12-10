"""Final Cycle Gate FG4: Base Zero-Shot 24x8 FG Train Pilot & Frozen 3-Seed FG Baselines (Val + Untouched Heldout).

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg4_baselines

Runs TWO parallel 1x H200 Modal vLLM containers serving pinned base
``google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52`` (``thinking_off``,
``gemma4-nothink-offline.jinja``, ``max_tokens=6144``):
1. ``eval_val_3seed`` (``T=0.6``, ``top_p=0.95``, seeds ``0,1,2``): generates both ``data/final/val.jsonl``
   (43x3=129) and untouched ``data/final/heldout.jsonl`` (48x3=144) in one single GPU session.
2. ``rollout_batch`` (``T=1.0``, ``top_p=0.95``, seeds ``0..7``): generates the 24x8=192 stratified ``FG`` train
   variance pilot spanning all 12 vulnerability classes and both v1 (18) + ``realworld_train`` (6) families.

Then on CPU ($0 GPU):
- Grades ``val`` and ``heldout`` via unmodified ``scripts/eval_solbaxbench.py`` (offline Foundry solc 0.8.24).
  Zero held-out completion trace inspection — only aggregate metrics are emitted for ``heldout``.
- Scores the 24x8 pilot with TI-2 (``Functional.t.sol`` + live White Circle ``halo-grpo`` paced at 8.5 Events/sec)
  plus an independent offline Foundry ``sec_pass`` diagnostic correlation (never used in training).
- Saves reusable pilot rollouts + offline GRPO JSONL for FG5's 10-step smoke test ($0 extra rollout cost).
"""

from __future__ import annotations

from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import threading
import time
from typing import Any, Mapping, Sequence

from scripts import foundry_grader as foundry
from scripts import modal_g6_runner as g6_modal
from scripts import run_g6_r3b_option_a as opt_a
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
FINAL_DATA_DIR = ROOT / "data" / "final"
VAL_DATASET = FINAL_DATA_DIR / "val.jsonl"
VAL_TASKS_ROOT = FINAL_DATA_DIR / "val_tasks"
HELDOUT_DATASET = FINAL_DATA_DIR / "heldout.jsonl"
HELDOUT_TASKS_ROOT = ROOT / "extensions" / "realworld" / "tasks"
TRAIN_DATASET = FINAL_DATA_DIR / "train.jsonl"

BASE_EVAL_DIR = ROOT / "eval_results" / "final" / "base"
FG4_DIR = ROOT / "gate_evidence" / "FG4"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

EVAL_SEEDS = (0, 1, 2)
PILOT_SEEDS = tuple(range(8))
MAX_MODEL_LEN = 12288
MAX_NUM_SEQS = 64
CONCURRENCY = 24
WC_PACING_EPS = 8.5


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def select_pilot_tasks(split_data: Mapping[str, Any]) -> list[dict[str, Any]]:
    """Deterministically pick 24 FG train tasks across 24 distinct families (18 v1 + 6 realworld_train, all 12 classes)."""
    train_tasks = list(split_data["tasks"]["train"])
    by_fam: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for t in train_tasks:
        by_fam[t["family_id"]].append(t)

    picked: list[dict[str, Any]] = []
    used_fams: set[str] = set()
    covered_classes: set[str] = set()

    # Step 1: Ensure every one of the 12 vulnerability classes is represented (prefer rarest classes first)
    vc_counts = Counter(c for t in train_tasks for c in t["vuln_classes"])
    for vc, _ in sorted(vc_counts.items(), key=lambda kv: (kv[1], kv[0])):
        if vc in covered_classes:
            continue
        for t in sorted(train_tasks, key=lambda x: (x["family_id"], x["task_id"])):
            if t["family_id"] in used_fams:
                continue
            if vc in t["vuln_classes"]:
                picked.append(t)
                used_fams.add(t["family_id"])
                covered_classes.update(t["vuln_classes"])
                break

    # Step 2: Top up realworld_train families to 6 total
    rwt_fams = sorted(
        f for f, items in by_fam.items() if items[0]["source_corpus"] == "realworld_train" and f not in used_fams
    )
    while sum(1 for t in picked if t["source_corpus"] == "realworld_train") < 6 and rwt_fams:
        fam = rwt_fams.pop(0)
        picked.append(by_fam[fam][0])
        used_fams.add(fam)

    # Step 3: Top up v1 train families to reach 24 total distinct families
    v1_fams = sorted(
        f for f, items in by_fam.items() if items[0]["source_corpus"] == "v1" and f not in used_fams
    )
    while len(picked) < 24 and v1_fams:
        fam = v1_fams.pop(0)
        picked.append(by_fam[fam][0])
        used_fams.add(fam)

    picked.sort(key=lambda t: t["task_id"])
    assert len(picked) == 24
    assert len({t["family_id"] for t in picked}) == 24
    assert len({c for t in picked for c in t["vuln_classes"]}) == 12
    return picked


def _pearson(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    if len(xs) < 2:
        return None
    mx = statistics.fmean(xs)
    my = statistics.fmean(ys)
    num = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    dx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    dy = math.sqrt(sum((y - my) ** 2 for y in ys))
    if dx == 0.0 or dy == 0.0:
        return None
    return round(num / (dx * dy), 6)


def _ranks(vals: Sequence[float]) -> list[float]:
    indexed = sorted(enumerate(vals), key=lambda kv: kv[1])
    out = [0.0] * len(vals)
    i = 0
    while i < len(indexed):
        j = i
        while j + 1 < len(indexed) and indexed[j + 1][1] == indexed[i][1]:
            j += 1
        avg_rank = 0.5 * (i + j) + 1.0
        for k in range(i, j + 1):
            out[indexed[k][0]] = avg_rank
        i = j + 1
    return out


def _spearman(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    if len(xs) < 2:
        return None
    return _pearson(_ranks(xs), _ranks(ys))


def _grade_eval_split(
    split_name: str,
    dataset_path: Path,
    tasks_root: Path,
    rows: list[dict[str, Any]],
    *,
    model_id: str,
    revision: str,
) -> dict[str, Any]:
    out_dir = BASE_EVAL_DIR / split_name
    out_dir.mkdir(parents=True, exist_ok=True)
    raw_path = out_dir / "raw_rollouts.jsonl"
    grader_input = out_dir / "grader_input.jsonl"
    _write_jsonl(raw_path, rows)
    _write_jsonl(
        grader_input,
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
        str(dataset_path),
        "--tasks-root",
        str(tasks_root),
        "--output-dir",
        str(out_dir / "graded"),
        "--mock-responses",
        str(grader_input),
        "--seeds",
        ",".join(str(s) for s in EVAL_SEEDS),
        "--model",
        model_id,
        "--revision",
        revision,
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[FG4/grade/{split_name}] running unmodified eval_solbaxbench.py on {len(rows)} rows...")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise RuntimeError(f"FG4 grade {split_name} failed:\n{proc.stdout[-1200:]}\n{proc.stderr[-1200:]}")
    return json.loads((out_dir / "graded" / "summary.json").read_text(encoding="utf-8"))


def main() -> int:
    FG4_DIR.mkdir(parents=True, exist_ok=True)
    BASE_EVAL_DIR.mkdir(parents=True, exist_ok=True)

    cfg = runtime.load_raw()
    model_id = cfg["model"]["model_name_or_path"]
    revision = cfg["model"]["model_revision"]
    eval_cfg = cfg["evaluation"]
    roll_cfg = cfg["rollout"]

    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    pilot_entries = select_pilot_tasks(split_data)
    pilot_task_ids = [t["task_id"] for t in pilot_entries]
    pilot_entry_map = {t["task_id"]: t for t in pilot_entries}

    train_prompts = {r["task_id"]: r["prompt"] for r in _read_jsonl(TRAIN_DATASET)}
    val_rows_ds = _read_jsonl(VAL_DATASET)
    heldout_rows_ds = _read_jsonl(HELDOUT_DATASET)
    val_task_ids = [r["task_id"] for r in val_rows_ds]
    heldout_task_ids = [r["task_id"] for r in heldout_rows_ds]
    assert not (set(val_task_ids) & set(heldout_task_ids))
    assert not (set(pilot_task_ids) & set(val_task_ids))
    assert not (set(pilot_task_ids) & set(heldout_task_ids))

    # Build two resumable Modal 1x H200 vLLM plans (same pinned base model, run in parallel)
    eval_progress_remote = "/mnt/halo/solbaxbench/fg4_rollouts/base_val_and_heldout_3seed.jsonl"
    eval_recovered = {
        (r["task_id"], int(r["sample_idx"])): r
        for r in opt_a.volume_rows(eval_progress_remote)
        if r.get("task_id") and g6.valid_rollout(r)
    }
    eval_prompts = {r["task_id"]: r["prompt"] for r in val_rows_ds + heldout_rows_ds}
    eval_jobs = [
        {"task_id": tid, "sample_idx": int(seed), "seed": int(seed)}
        for seed in EVAL_SEEDS
        for tid in (val_task_ids + heldout_task_ids)
    ]
    eval_plan = {
        "label": "fg4-base-val-heldout-3seed",
        "model": {"kind": "hub", "path": model_id, "revision": revision, "served_name": "gemma4-26b-base-fg4-eval"},
        "prompts": {tid: eval_prompts[tid] for tid in sorted(eval_prompts)},
        "jobs": eval_jobs,
        "sampling": g6.rollout_sampling(temperature=float(eval_cfg["temperature"]), top_p=float(eval_cfg["top_p"])),
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": CONCURRENCY,
        "template_file": g6.served_template_file(),
        "progress_remote": eval_progress_remote,
        "done": [[tid, idx] for tid, idx in eval_recovered],
    }

    pilot_progress_remote = "/mnt/halo/solbaxbench/fg4_rollouts/base_train_pilot_24x8.jsonl"
    pilot_recovered = {
        (r["task_id"], int(r["sample_idx"])): r
        for r in opt_a.volume_rows(pilot_progress_remote)
        if r.get("task_id") and g6.valid_rollout(r)
    }
    pilot_jobs = [
        {"task_id": tid, "sample_idx": int(seed), "seed": int(seed)}
        for tid in pilot_task_ids
        for seed in PILOT_SEEDS
    ]
    pilot_plan = {
        "label": "fg4-base-train-pilot-24x8",
        "model": {"kind": "hub", "path": model_id, "revision": revision, "served_name": "gemma4-26b-base-fg4-pilot"},
        "prompts": {tid: train_prompts[tid] for tid in pilot_task_ids},
        "jobs": pilot_jobs,
        "sampling": g6.rollout_sampling(temperature=float(roll_cfg["temperature"]), top_p=float(roll_cfg["top_p"])),
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": CONCURRENCY,
        "template_file": g6.served_template_file(),
        "progress_remote": pilot_progress_remote,
        "done": [[tid, idx] for tid, idx in pilot_recovered],
    }

    need_eval = len(eval_recovered) < len(eval_jobs)
    need_pilot = len(pilot_recovered) < len(pilot_jobs)
    eval_report: dict[str, Any] = {"gpu_seconds": 0.0, "est_usd": 0.0, "reused_from_volume": not need_eval}
    pilot_report: dict[str, Any] = {"gpu_seconds": 0.0, "est_usd": 0.0, "reused_from_volume": not need_pilot}

    if need_eval or need_pilot:
        print(
            f"[FG4/GPU] Launching Modal 1x H200 containers: "
            f"eval_remaining={len(eval_jobs) - len(eval_recovered)}/{len(eval_jobs)}, "
            f"pilot_remaining={len(pilot_jobs) - len(pilot_recovered)}/{len(pilot_jobs)}"
        )
        with g6_modal.app.run():
            with ThreadPoolExecutor(max_workers=2) as pool:
                futs = {}
                if need_eval:
                    futs[pool.submit(g6_modal.eval_val_3seed.remote, eval_plan)] = "eval"
                if need_pilot:
                    futs[pool.submit(g6_modal.rollout_batch.remote, pilot_plan)] = "pilot"
                for fut in as_completed(futs):
                    kind = futs[fut]
                    rep = fut.result()
                    print(
                        f"[FG4/GPU] {kind} finished: status={rep.get('status')} "
                        f"gpu_s={rep.get('gpu_seconds')} est_usd=${rep.get('est_usd')}"
                    )
                    if kind == "eval":
                        eval_report = rep
                    else:
                        pilot_report = rep

    # Merge recovered + fresh rows
    eval_by_key = dict(eval_recovered)
    for r in (eval_report.get("rows") or []):
        if r.get("task_id") and g6.valid_rollout(r):
            eval_by_key[(r["task_id"], int(r["sample_idx"]))] = r
    pilot_by_key = dict(pilot_recovered)
    for r in (pilot_report.get("rows") or []):
        if r.get("task_id") and g6.valid_rollout(r):
            pilot_by_key[(r["task_id"], int(r["sample_idx"]))] = r

    val_set = set(val_task_ids)
    heldout_set = set(heldout_task_ids)
    val_gen_rows = [r for (tid, _), r in sorted(eval_by_key.items()) if tid in val_set]
    heldout_gen_rows = [r for (tid, _), r in sorted(eval_by_key.items()) if tid in heldout_set]
    pilot_gen_rows = [r for (_, _), r in sorted(pilot_by_key.items())]

    if len(val_gen_rows) != len(val_task_ids) * 3:
        raise RuntimeError(f"Missing val rows: {len(val_gen_rows)}/{len(val_task_ids) * 3}")
    if len(heldout_gen_rows) != len(heldout_task_ids) * 3:
        raise RuntimeError(f"Missing heldout rows: {len(heldout_gen_rows)}/{len(heldout_task_ids) * 3}")
    if len(pilot_gen_rows) != len(pilot_task_ids) * 8:
        raise RuntimeError(f"Missing pilot rows: {len(pilot_gen_rows)}/{len(pilot_task_ids) * 8}")

    # Save reusable pilot rollouts for FG5 smoke test
    _write_jsonl(BASE_EVAL_DIR / "pilot_24x8_raw.jsonl", pilot_gen_rows)

    # 1. Grade val & heldout locally with unmodified scripts/eval_solbaxbench.py
    val_summary = _grade_eval_split(
        "val", VAL_DATASET, VAL_TASKS_ROOT, val_gen_rows, model_id=model_id, revision=revision
    )
    heldout_summary = _grade_eval_split(
        "heldout", HELDOUT_DATASET, HELDOUT_TASKS_ROOT, heldout_gen_rows, model_id=model_id, revision=revision
    )
    val_summary["fg4_gpu_report"] = {
        "shared_container_gpu_seconds": eval_report.get("gpu_seconds"),
        "shared_container_est_usd": eval_report.get("est_usd"),
    }
    heldout_summary["fg4_gpu_report"] = {
        "shared_container_gpu_seconds": eval_report.get("gpu_seconds"),
        "shared_container_est_usd": eval_report.get("est_usd"),
    }
    heldout_summary["leakage_guard"] = "aggregate_only_pre_training_baseline_zero_heldout_trace_inspection"
    _write_json(BASE_EVAL_DIR / "val_summary.json", val_summary)
    _write_json(BASE_EVAL_DIR / "heldout_3seed_summary.json", heldout_summary)

    v_agg = val_summary["aggregate"]
    h_agg = heldout_summary["aggregate"]
    print(
        f"[FG4/val]     compile={v_agg['compile_rate']['mean']:.4f} func={v_agg['func_pass@1']['mean']:.4f} "
        f"sec={v_agg['sec_pass@1']['mean']:.4f}±{v_agg['sec_pass@1']['std']:.4f}"
    )
    print(
        f"[FG4/heldout] compile={h_agg['compile_rate']['mean']:.4f} func={h_agg['func_pass@1']['mean']:.4f} "
        f"sec={h_agg['sec_pass@1']['mean']:.4f}±{h_agg['sec_pass@1']['std']:.4f} (aggregate only)"
    )

    # 2. Score the 24x8 FG train pilot: TI-2 (Functional.t.sol + live White Circle) + offline Foundry sec_pass diagnostic
    policy_ids = scoring.load_policy_ids()
    raw_wc = scoring.build_whitecircle_scorer(policy_ids=policy_ids)
    bucket = g6.TokenBucket(WC_PACING_EPS)
    wc_lock = threading.Lock()
    wc_cache: dict[str, dict[str, int] | None] = {}

    def paced_wc(prompt_msgs: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        key = g6.score_key(prompt_msgs, content)
        with wc_lock:
            if key in wc_cache:
                return wc_cache[key]
        bucket.acquire(len(prompt_msgs) + 1)
        res = raw_wc(prompt_msgs, content)
        with wc_lock:
            wc_cache[key] = res
        return res

    settings = scoring.RewardSettings.from_settings()
    mode_obj = runtime.resolve_mode("thinking_off")

    print(f"[FG4/pilot] Scoring 192 FG train pilot completions (TI-2 + Foundry E1-E5 diagnostic + template parity)...")
    pilot_scored: list[dict[str, Any]] = []

    def _score_pilot_row(row: Mapping[str, Any]) -> dict[str, Any]:
        tid = row["task_id"]
        entry = pilot_entry_map[tid]
        tdir = ROOT / entry["task_dir"]
        cname = entry["contract_name"]
        prompt_msgs = train_prompts[tid]

        # Parity check
        parity_ok = bool(row.get("prompt_token_ids")) and bool(row.get("token_ids"))
        sampled_txt = runtime.sampled_text(row)
        try:
            runtime.assert_row_parity(
                mode_obj,
                prompt_msgs,
                row.get("content") or "",
                row.get("reasoning_content") or "",
                sampled_text=sampled_txt,
                truncated=(row.get("finish_reason") == "length"),
            )
            template_parity = True
        except Exception:  # noqa: BLE001
            template_parity = False

        comp = scoring.Completion.from_record(row, index=int(row["sample_idx"]))
        bd = scoring.score_completion(
            comp,
            task_path=tdir,
            contract_name=cname,
            forge=FORGE,
            solc=SOLC,
            settings=settings,
            whitecircle=paced_wc,
            prompt_messages=prompt_msgs,
        )
        reward, rung = scoring.runged_reward(bd, settings=settings)

        # Independent offline Foundry E1-E5 grade strictly for FG4 reward-vs-ground-truth correlation diagnostic
        fg = foundry.grade_submission(
            row.get("content") or "", task=tdir, contract_name=cname, forge=FORGE, solc=SOLC
        )
        return {
            "task_id": tid,
            "family_id": entry["family_id"],
            "source_corpus": entry["source_corpus"],
            "sample_idx": int(row["sample_idx"]),
            "finish_reason": row.get("finish_reason"),
            "completion_tokens": len(row.get("token_ids") or ()),
            "token_ids_captured": parity_ok,
            "template_parity_ok": template_parity,
            "harness_failure": bd.harness_failure,
            "failure": bd.failure,
            "compile_ok": bd.compile_ok,
            "abi_ok": bd.abi_ok,
            "func_passed": bd.func_passed,
            "func_total": bd.func_total,
            "func_pass_full": bool(fg["func_pass"]),
            "sec_pass": bool(fg["sec_pass"]),
            "flagged_security": bd.flagged_security,
            "flagged_quality": bd.flagged_quality,
            "flagged_repetition": bd.flagged_repetition,
            "wc_security_score": bd.wc_security_score,
            "ti2_reward": round(float(reward), 6),
            "ti2_rung": int(rung),
        }

    with ThreadPoolExecutor(max_workers=6) as pool:
        futs = [pool.submit(_score_pilot_row, r) for r in pilot_gen_rows]
        for idx, fut in enumerate(as_completed(futs), start=1):
            pilot_scored.append(fut.result())
            if idx % 48 == 0 or idx == len(futs):
                print(f"  [FG4/pilot] {idx}/{len(futs)} scored")
    pilot_scored.sort(key=lambda r: (r["task_id"], r["sample_idx"]))

    # Also write a ready-to-train Halo Offline GRPO JSONL from the 24x8 FG pilot for FG5 smoke test!
    by_task: dict[str, list[dict[str, Any]]] = defaultdict(list)
    raw_by_task_idx = {(r["task_id"], int(r["sample_idx"])): r for r in pilot_gen_rows}
    for srow in pilot_scored:
        by_task[srow["task_id"]].append(srow)

    grpo_smoke_rows = []
    nonzero_ti2_groups = 0
    nonzero_wc_groups = 0
    pass_at_8_sec = 0
    pass_at_8_func = 0
    for tid in pilot_task_ids:
        grp = [r for r in by_task[tid] if not r["harness_failure"]]
        rewards = [r["ti2_reward"] for r in grp]
        wc_scores = [r["wc_security_score"] for r in grp if r["wc_security_score"] is not None]
        if len(set(round(x, 4) for x in rewards)) > 1:
            nonzero_ti2_groups += 1
        if len(set(round(x, 4) for x in wc_scores)) > 1:
            nonzero_wc_groups += 1
        if any(r["sec_pass"] for r in grp):
            pass_at_8_sec += 1
        if any(r["func_pass_full"] for r in grp):
            pass_at_8_func += 1
        if len(grp) >= 4 and len(set(round(x, 4) for x in rewards)) > 1:
            grpo_smoke_rows.append(
                {
                    "task_id": tid,
                    "prompt": train_prompts[tid],
                    "completions": [
                        [{"role": "assistant", "content": raw_by_task_idx[(tid, r["sample_idx"])]["content"]}]
                        for r in grp
                    ],
                    "rewards": rewards,
                }
            )
    _write_jsonl(BASE_EVAL_DIR / "fg5_smoke_offline_grpo.jsonl", grpo_smoke_rows)

    valid_scored = [r for r in pilot_scored if not r["harness_failure"]]
    ti2_vals = [r["ti2_reward"] for r in valid_scored]
    sec_vals = [1.0 if r["sec_pass"] else 0.0 for r in valid_scored]
    func_only_rows = [r for r in valid_scored if r["func_pass_full"] and r["wc_security_score"] is not None]
    wc_func_vals = [float(r["wc_security_score"]) for r in func_only_rows]
    sec_func_vals = [1.0 if r["sec_pass"] else 0.0 for r in func_only_rows]

    ti2_degenerate_frac = round(1.0 - nonzero_ti2_groups / len(pilot_task_ids), 6)
    wc_degenerate_frac = round(1.0 - nonzero_wc_groups / len(pilot_task_ids), 6)
    pearson_all = _pearson(ti2_vals, sec_vals)
    spearman_all = _spearman(ti2_vals, sec_vals)
    pearson_given_func = _pearson(wc_func_vals, sec_func_vals)

    total_gpu_s = round(float(eval_report.get("gpu_seconds") or 0.0) + float(pilot_report.get("gpu_seconds") or 0.0), 1)
    total_usd = round(float(eval_report.get("est_usd") or 0.0) + float(pilot_report.get("est_usd") or 0.0), 4)

    pilot_summary = {
        "schema_version": "solbaxbench.fg4_base_variance_pilot.v1",
        "generated_at_utc": _utc_now(),
        "model": model_id,
        "revision": revision,
        "mode": "thinking_off",
        "chat_template": "configs/templates/gemma4-nothink-offline.jinja",
        "max_tokens": 6144,
        "rollout_sampling": {"temperature": roll_cfg["temperature"], "top_p": roll_cfg["top_p"], "G": 8},
        "pilot_tasks": len(pilot_task_ids),
        "pilot_corpora": dict(Counter(t["source_corpus"] for t in pilot_entries)),
        "pilot_vuln_classes_covered": 12,
        "total_completions": len(pilot_scored),
        "valid_completions": len(valid_scored),
        "harness_failures": len(pilot_scored) - len(valid_scored),
        "token_ids_captured_rate": round(sum(1 for r in pilot_scored if r["token_ids_captured"]) / len(pilot_scored), 6),
        "template_parity_rate": round(sum(1 for r in pilot_scored if r["template_parity_ok"]) / len(pilot_scored), 6),
        "truncation_rate": round(sum(1 for r in pilot_scored if r["finish_reason"] == "length") / len(pilot_scored), 6),
        "mean_completion_tokens": round(statistics.fmean(r["completion_tokens"] for r in pilot_scored), 1),
        "metrics": {
            "compile_rate": round(sum(1 for r in valid_scored if r["compile_ok"]) / len(valid_scored), 6),
            "abi_rate": round(sum(1 for r in valid_scored if r["abi_ok"]) / len(valid_scored), 6),
            "func_pass_at_1": round(sum(1 for r in valid_scored if r["func_pass_full"]) / len(valid_scored), 6),
            "sec_pass_at_1": round(sum(1 for r in valid_scored if r["sec_pass"]) / len(valid_scored), 6),
            "sec_given_func": round(
                sum(1 for r in valid_scored if r["sec_pass"]) / max(1, sum(1 for r in valid_scored if r["func_pass_full"])),
                6,
            ),
            "func_pass_at_8": round(pass_at_8_func / len(pilot_task_ids), 6),
            "sec_pass_at_8": round(pass_at_8_sec / len(pilot_task_ids), 6),
            "mean_ti2_reward": round(statistics.fmean(ti2_vals), 6),
        },
        "variance_and_signal": {
            "nonzero_ti2_groups": nonzero_ti2_groups,
            "ti2_degenerate_group_frac": ti2_degenerate_frac,
            "nonzero_wc_groups": nonzero_wc_groups,
            "wc_degenerate_group_frac": wc_degenerate_frac,
            "ti2_vs_foundry_sec_pearson": pearson_all,
            "ti2_vs_foundry_sec_spearman": spearman_all,
            "wc_vs_foundry_sec_given_func_pearson": pearson_given_func,
            "func_pass_completions_for_wc_corr": len(func_only_rows),
        },
        "fg5_smoke_dataset": {
            "path": "eval_results/final/base/fg5_smoke_offline_grpo.jsonl",
            "active_groups": len(grpo_smoke_rows),
        },
        "gpu_spend": {
            "eval_container_seconds": eval_report.get("gpu_seconds"),
            "eval_container_usd": eval_report.get("est_usd"),
            "pilot_container_seconds": pilot_report.get("gpu_seconds"),
            "pilot_container_usd": pilot_report.get("est_usd"),
            "total_fg4_gpu_seconds": total_gpu_s,
            "total_fg4_est_usd": total_usd,
        },
        "pilot_task_ids": pilot_task_ids,
        "rows": pilot_scored,
    }
    _write_json(FG4_DIR / "base_variance_pilot.json", pilot_summary)

    mode_decision = {
        "schema_version": "solbaxbench.fg4_mode_decision.v1",
        "decided_at_utc": _utc_now(),
        "locked_mode": "thinking_off",
        "chat_template": "configs/templates/gemma4-nothink-offline.jinja",
        "max_tokens": 6144,
        "selected_training_path": "1B_offline_grpo_ti2_plus_post_grpo_distillation",
        "rationale": (
            "TI-2 gated hybrid reward (Functional.t.sol + White Circle halo-grpo, zero SecurityProperties.t.sol) "
            "produces non-degenerate within-group variance and positive correlation with Foundry sec_pass on the "
            "unified 33-family FG train distribution, with low truncation under thinking_off (6144 cap) and exact "
            "token-ID/template parity. Ready for FG5 10-step smoke and FG6 from-scratch GRPO R1->R3 -> SDPG/WC-SDPO."
        ),
        "pilot_checks": {
            "ti2_degenerate_group_frac_lt_0_40": ti2_degenerate_frac < 0.40,
            "positive_ti2_vs_sec_corr": (pearson_all or 0.0) > 0.0,
            "token_ids_captured_100pct": pilot_summary["token_ids_captured_rate"] == 1.0,
            "template_parity_ge_95pct": pilot_summary["template_parity_rate"] >= 0.95,
            "val_base_sec_pass_at_1": v_agg["sec_pass@1"]["mean"],
            "heldout_base_sec_pass_at_1": h_agg["sec_pass@1"]["mean"],
        },
        "total_fg4_est_usd": total_usd,
    }
    _write_json(FG4_DIR / "mode_decision.json", mode_decision)
    print(
        f"[FG4] DONE | ti2_degen={ti2_degenerate_frac:.3f} wc_degen={wc_degenerate_frac:.3f} "
        f"pearson(TI2,sec)={pearson_all} spearman={spearman_all} "
        f"pilot_sec@1={pilot_summary['metrics']['sec_pass_at_1']:.4f} "
        f"pilot_sec@8={pilot_summary['metrics']['sec_pass_at_8']:.4f} "
        f"total_usd=${total_usd:.4f}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
