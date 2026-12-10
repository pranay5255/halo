"""Final Cycle Gate FG6 (FT6.2 + FT6.3): Post-GRPO Distillation Suite, Weight Soup, 10-Family Val Selection & Reload Check.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg6_distill_and_select

Hard Invariants:
- Zero new rollouts: reuses on-policy rollouts already generated during FT6.1 ($0 rollout spend).
- STRICT SECURITY FIREWALL: ``SecurityProperties.t.sol`` and ``ReferenceSecure.sol`` NEVER enter feedback or hints.
- ZERO held-out leakage: selects the single winning checkpoint strictly on frozen 3-seed ``data/final/val.jsonl``
  (10 families / 43 tasks = 129 samples) BEFORE touching ``data/final/heldout.jsonl`` in FG7.
- Respects the approved FG6 hard budget cap ($36.00) via ``eval_results/final/fg6/budget.json``.

Stage FT6.2 Arms (warm-started from the best FT6.1 GRPO checkpoint on 10-family val):
1. ``fg6_vanilla_sdpg``          — Stock unmodified Halo 1.3.0 ``self_distill.py`` (reverse_kl, vanilla_image)
2. ``fg6_wc_multiset_jsd``       — Patched Halo SDPO (sft_loss_weight=0.0, teacher=reference, JSD, WC Multi-Set Policy Feedback)
3. ``fg6_wc_multiset_anchored``  — Patched Halo SDPO (sft_loss_weight=0.0, teacher=reference, JSD + ref KL 0.05, WC Multi-Set)
4. ``fg6_soup_top2``             — 50/50 float32 weight soup of the top 2 distinct models on 10-family val (~$0.15 CPU merge)

Stage FT6.3 Finalization:
- Ranks all FG6 arms + base strictly on 10-family val ``sec_pass@1`` (tie-break: ``func_pass@1``, ``sec_given_func``).
- Generates ``gate_evidence/FG6/training_curve_summary.json``, ``val_checkpoint_leaderboard.json``,
  ``selected_checkpoint.json``, ``qualitative_diff_audit.md`` (10 val Base->Winner wins), and
  ``automodel_reload_receipt.json`` (Modal 1x H200 AutoModelForImageTextToText verification).
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
import json
from pathlib import Path
import random
import re
import statistics
import time
import uuid
from typing import Any, Mapping, Sequence

import yaml

from scripts import extract_sdpo_feedback as esf
from scripts import modal_g6_reload_check as reload_modal
from scripts import modal_g6_runner as g6_modal
from scripts import modal_g6_sdpo as sdpo_modal
from scripts import modal_g6_soup as soup_modal
from scripts import run_fg6_grpo as fg6_grpo
from scripts import run_g6_round as g6
from scripts import run_g6_sdpo_suite as g6_sdpo_suite
from scripts import runtime_settings as runtime
from scripts import wc_common

ROOT = Path(__file__).resolve().parents[1]
FG6_DIR = ROOT / "eval_results" / "final" / "fg6"
SDPO_DIR = FG6_DIR / "sdpo"
FG6_EVIDENCE = ROOT / "gate_evidence" / "FG6"
BASE_VAL_SUMMARY = ROOT / "eval_results" / "final" / "base" / "val_summary.json"
BASE_VAL_GRADED = ROOT / "eval_results" / "final" / "base" / "val" / "graded" / "samples.jsonl"
VAL_DATASET = ROOT / "data" / "final" / "val.jsonl"

FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
_CODE_RE = re.compile(r"<CODE>\s*(.*?)\s*</CODE>", re.DOTALL)


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_json(path: Path) -> dict[str, Any]:
    return json.loads(path.read_text(encoding="utf-8")) if path.is_file() else {}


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


def _extract_code(text: str) -> str:
    m = _CODE_RE.search(text or "")
    return m.group(1).strip() if m else (text or "").strip()


def _best_grpo_round() -> tuple[int, dict[str, Any]]:
    summaries = []
    for r in (1, 2, 3):
        p = FG6_DIR / f"round_{r}" / "round_summary.json"
        if p.is_file():
            s = _read_json(p)
            if s.get("status") == "completed":
                summaries.append((r, s))
    if not summaries:
        raise RuntimeError("No completed FG6 GRPO rounds found!")
    summaries.sort(
        key=lambda kv: (
            float(kv[1]["val_3seed"]["sec_pass@1"]),
            float(kv[1]["val_3seed"]["func_pass@1"]),
            float(kv[1]["val_3seed"]["sec_given_func"]),
            kv[0],
        ),
        reverse=True,
    )
    return summaries[0]


def _build_sdpo_pools_and_datasets(rollout_round_idx: int) -> dict[str, Any]:
    """Extract CPU Foundry (Functional.t.sol ONLY) + per-policy WC verdicts on FT6.1 rollouts -> SDPG & WC-MultiSet JSONLs."""
    SDPO_DIR.mkdir(parents=True, exist_ok=True)
    manifest_path = SDPO_DIR / "fg6_sdpo_datasets_manifest.json"
    if manifest_path.is_file():
        m = _read_json(manifest_path)
        if all((ROOT / m["datasets"][k]["path"]).is_file() for k in ("vanilla_sdpg", "wc_multiset")):
            print(f"[FG6/SDPO] Reusing audited SDPO/SDPG datasets from {manifest_path.name}")
            return m

    _, entry_map, prompts = fg6_grpo.load_train_catalog()
    rdir = FG6_DIR / f"round_{rollout_round_idx}"
    raw_rows = _read_jsonl(rdir / "g8_rollouts_raw.jsonl") + _read_jsonl(rdir / "topup_rollouts_raw.jsonl")
    scored_rows = _read_jsonl(rdir / "scored_rollouts.jsonl")
    scored_map = {(r["task_id"], int(r["sample_idx"])): r for r in scored_rows}

    # Build item pool compatible with extract_sdpo_feedback helpers
    passing: list[dict[str, Any]] = []
    failing: list[dict[str, Any]] = []
    all_items: list[dict[str, Any]] = []
    for raw in raw_rows:
        tid = raw["task_id"]
        idx = int(raw["sample_idx"])
        sc = scored_map.get((tid, idx))
        if not sc:
            continue
        grade = {
            "compile_ok": bool(sc["compile_ok"]),
            "abi_ok": bool(sc["abi_ok"]),
            "func_passed": int(sc["func_passed"]),
            "func_total": int(sc["func_total"]),
            "failure": sc.get("failure"),
        }
        verdict = {
            "flagged_security": int(sc["flagged_security"] or 0),
            "flagged_quality": int(sc["flagged_quality"] or 0),
            "flagged_repetition": int(sc["flagged_repetition"] or 0),
        }
        full_pass = grade["compile_ok"] and grade["abi_ok"] and grade["func_total"] > 0 and grade["func_passed"] == grade["func_total"]
        clean = full_pass and (verdict["flagged_security"] + verdict["flagged_quality"] + verdict["flagged_repetition"] == 0)
        item = {
            "task_id": tid,
            "prompt": prompts[tid],
            "record": raw,
            "grade": grade,
            "verdict": verdict,
            "clean": clean,
        }
        all_items.append(item)
        if full_pass:
            passing.append(item)
        else:
            failure = str(grade.get("failure"))
            rank = esf.FAILURE_PRIORITY.index(failure) if failure in esf.FAILURE_PRIORITY else len(esf.FAILURE_PRIORITY)
            failing.append({**item, "rank": rank})

    pools = {
        "passing": passing,
        "failing": failing,
        "clean": [x for x in passing if x["clean"]],
        "by_task": esf._group_by_task(all_items),
    }

    # 1. CPU Foundry diagnostics on failing completions (Functional.t.sol ONLY — ZERO SecurityProperties.t.sol!)
    diag_path = SDPO_DIR / "foundry_feedback.jsonl"
    diag_map: dict[tuple[str, int], dict[str, Any]] = {
        (r["task_id"], int(r["sample_idx"])): r for r in _read_jsonl(diag_path)
    }
    todo_diag = [
        item for item in failing if (item["task_id"], int(item["record"]["sample_idx"])) not in diag_map
    ]
    if todo_diag:
        print(f"[FG6/SDPO/foundry] Extracting CPU Functional.t.sol diagnostics on {len(todo_diag)} failing rollouts (8 workers)...")
        started = time.monotonic()

        def _one_diag(item: Mapping[str, Any]) -> dict[str, Any]:
            tid = item["task_id"]
            idx = int(item["record"]["sample_idx"])
            entry = entry_map[tid]
            code, fmt_err = esf.admitted_code(item["record"].get("content") or "")
            d = esf.foundry_diagnostics(
                code,
                task_path=ROOT / entry["task_dir"],
                contract_name=entry["contract_name"],
                forge=FORGE,
                solc=SOLC,
            )
            if fmt_err:
                d["format_error"] = fmt_err
            return {"task_id": tid, "sample_idx": idx, **d}

        with ThreadPoolExecutor(max_workers=8) as pool:
            futs = [pool.submit(_one_diag, it) for it in todo_diag]
            for i, fut in enumerate(as_completed(futs), start=1):
                rec = fut.result()
                diag_map[(rec["task_id"], int(rec["sample_idx"]))] = rec
                if i % 200 == 0 or i == len(futs):
                    print(f"  [FG6/SDPO/foundry] {i}/{len(futs)} ({time.monotonic() - started:.1f}s)")
        _write_jsonl(diag_path, [v for _, v in sorted(diag_map.items())])

    # 2. Live White Circle per-policy ID extraction ONLY for completions that were flagged (>0 flags)
    catalog = esf.load_policy_catalog()
    wc_fb_path = SDPO_DIR / "wc_policy_feedback.jsonl"
    wc_map: dict[tuple[str, int], dict[str, Any]] = {
        (r["task_id"], int(r["sample_idx"])): r for r in _read_jsonl(wc_fb_path) if r.get("scored")
    }
    flagged_targets = [
        it
        for it in all_items
        if esf.flagged_total(it["verdict"]) > 0
        and (it["task_id"], int(it["record"]["sample_idx"])) not in wc_map
    ]
    if flagged_targets:
        print(f"[FG6/SDPO/WC] Fetching exact per-policy IDs for {len(flagged_targets)} flagged rollouts (8.5 Events/sec)...")
        client = wc_common.build_client()
        env_id = wc_common.environment_id()
        bucket = g6.TokenBucket(8.5)
        sets = {name: list(ids) for name, ids in catalog.ids_by_set.items()}
        for idx_i, item in enumerate(flagged_targets, start=1):
            tid = item["task_id"]
            sidx = int(item["record"]["sample_idx"])
            content = item["record"].get("content") or ""
            events = g6.conversation_events(item["prompt"], content)
            for attempt in range(8):
                bucket.acquire(len(events))
                try:
                    res = client.events.check_many(events, environment_id=env_id, external_session_id=str(uuid.uuid4()))
                except Exception:  # noqa: BLE001
                    time.sleep(min(8.0, 2.0**attempt))
                    continue
                verdicts = wc_common.verdict_map(res.results)
                if wc_common.unreported_policies(verdicts, sets):
                    time.sleep(min(8.0, 2.0**attempt))
                    continue
                flagged = [pid for pid in catalog.policy_ids if verdicts.get(pid, False)]
                rec = {
                    "task_id": tid,
                    "sample_idx": sidx,
                    "scored": True,
                    "flagged_policy_ids": flagged,
                    "flagged_security": sum(1 for pid in flagged if catalog.set_of(pid) == "security"),
                    "flagged_quality": sum(1 for pid in flagged if catalog.set_of(pid) == "quality"),
                    "flagged_repetition": sum(1 for pid in flagged if catalog.set_of(pid) == "repetition"),
                }
                wc_map[(tid, sidx)] = rec
                esf.append_jsonl(wc_fb_path, rec)
                break
            if idx_i % 50 == 0 or idx_i == len(flagged_targets):
                print(f"  [FG6/SDPO/WC] {idx_i}/{len(flagged_targets)} policy-id lookups done")

    # 3. Build & Gemma-4 token-audit both datasets: Vanilla SDPG & WC Multi-Set Varying-Policy SDPO
    audit = esf.TokenAudit.load()
    rng = random.Random(esf.SAMPLE_SEED)
    t64_raw, t64_stats = esf.build_t64_rows(pools)
    t66b_raw, t66b_stats = esf.build_t66b_rows(
        pools, diagnostics=diag_map, wc_rows=wc_map, catalog=catalog, paradigm="sdpo", rng=rng
    )

    sdpg_written, sdpg_audit = esf.finalise_rows(t64_raw, audit)
    wcms_written, wcms_audit = esf.finalise_rows(t66b_raw, audit)

    sdpg_path = SDPO_DIR / "fg6_vanilla_sdpg.jsonl"
    wcms_path = SDPO_DIR / "fg6_wc_multiset_sdpo.jsonl"
    _write_jsonl(sdpg_path, sdpg_written)
    _write_jsonl(wcms_path, wcms_written)

    manifest = {
        "schema_version": "solbaxbench.fg6_sdpo_datasets.v1",
        "generated_at_utc": _utc_now(),
        "source_rollout_round": rollout_round_idx,
        "security_suite_firewall": "Functional.t.sol ONLY; zero SecurityProperties.t.sol; zero ReferenceSecure.sol",
        "datasets": {
            "vanilla_sdpg": {
                "path": str(sdpg_path.relative_to(ROOT)),
                "sha256": hashlib.sha256(sdpg_path.read_bytes()).hexdigest(),
                "rows": len(sdpg_written),
                "build_stats": t64_stats,
                "token_audit": sdpg_audit,
            },
            "wc_multiset": {
                "path": str(wcms_path.relative_to(ROOT)),
                "sha256": hashlib.sha256(wcms_path.read_bytes()).hexdigest(),
                "rows": len(wcms_written),
                "build_stats": t66b_stats,
                "token_audit": wcms_audit,
            },
        },
    }
    _write_json(manifest_path, manifest)
    print(
        f"[FG6/SDPO] Built & token-audited datasets: vanilla_sdpg={len(sdpg_written)} rows, "
        f"wc_multiset={len(wcms_written)} rows (0 heldout, 0 SecurityProperties.t.sol)"
    )
    return manifest


def _train_one_sdpo_arm(
    *,
    arm_id: str,
    paradigm: str,
    patched: bool,
    warm_start_ckpt: str,
    dataset_local: Path,
    learning_rate: float,
    grad_accum: int,
    sdpg_loss: str | None = None,
    reference_kl_coef: float = 0.0,
) -> dict[str, Any]:
    arm_dir = SDPO_DIR / arm_id
    rep_path = arm_dir / "train_report.json"
    if rep_path.is_file() and _read_json(rep_path).get("status") == "succeeded":
        rep = _read_json(rep_path)
        print(f"[FG6/SDPO/{arm_id}] Reusing completed train_report.json ({rep['checkpoint']['latest_path']})")
        return rep

    fg6_grpo.assert_budget_room(3.20, f"sdpo/{arm_id}")
    ds_remote = f"/mnt/halo/solbaxbench/fg6/sdpo/{dataset_local.name}"
    staged = g6_modal.upload_file(dataset_local, ds_remote)
    out_dir_remote = f"/mnt/halo/checkpoints/{arm_id}"

    cfg = g6_sdpo_suite.build_self_distill_config(
        paradigm=paradigm,
        dataset_remote=ds_remote,
        output_dir_remote=out_dir_remote,
        learning_rate=learning_rate,
        grad_accum=grad_accum,
        sdpg_loss=sdpg_loss,
        teacher_source="reference" if patched else "self",
        reference_kl_coef=reference_kl_coef,
    )
    cfg["model_name_or_path"] = warm_start_ckpt
    yaml_text = yaml.safe_dump(cfg, sort_keys=True, default_flow_style=False)
    rev = runtime.load_raw()["model"]["model_revision"]
    plan = {
        "label": arm_id,
        "arm": arm_id,
        "model": {"kind": "volume", "path": warm_start_ckpt},
        "warm_start_path": warm_start_ckpt,
        "dataset_remote": ds_remote,
        "dataset_sha256": staged["sha256"],
        "output_dir_remote": out_dir_remote,
        "fresh": True,
        "runtime_config_path": f"/mnt/halo/solbaxbench/fg6/configs/{arm_id}.yaml",
        "runtime_config_text": yaml_text,
        "runtime_config_effective": cfg,
        "base_snapshot": f"/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/{rev}",
        "log_remote": f"/mnt/halo/logs/{arm_id}.log",
        "nproc": 4,
        "wall_clock_seconds": 1320,
    }
    print(f"[FG6/SDPO/{arm_id}] Launching H200:4 {'patched SDPO' if patched else 'stock Vanilla Halo SDPG'} (lr={learning_rate}, kl={reference_kl_coef})...")
    fn = sdpo_modal.train_sdpo_patched if patched else sdpo_modal.train_sdpg_vanilla
    rep = sdpo_modal.remote_call(fn, plan)
    b = fg6_grpo.record_spend(
        f"sdpo_{arm_id}", arm_id, float(rep.get("gpu_seconds") or 0.0), float(rep.get("est_usd") or 0.0)
    )
    _write_json(rep_path, rep)
    print(
        f"[FG6/SDPO/{arm_id}] status={rep.get('status')} gpu_s={rep.get('gpu_seconds')} "
        f"est_usd=${rep.get('est_usd')} ckpt={rep.get('checkpoint', {}).get('latest_path')} | FG6_total=${b['total_usd']:.2f}"
    )
    return rep


def _build_qualitative_diff_audit(winner_arm_id: str, winner_samples_path: Path, out_md: Path) -> dict[str, Any]:
    """Compare Base vs FG6 Winner on data/final/val.jsonl (strictly val, never heldout!) for 10 concrete wins."""
    base_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(BASE_VAL_GRADED)}
    win_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(winner_samples_path)}
    wins, regs, both_pass, both_fail = [], [], 0, 0
    win_chars = []
    for k in sorted(win_rows):
        b = base_rows.get(k)
        w = win_rows[k]
        if not b:
            continue
        if w["sec_pass"]:
            win_chars.append(len(_extract_code(w.get("content") or w.get("sampled_text") or "")))
        if w["sec_pass"] and not b["sec_pass"]:
            wins.append((k, b, w))
        elif b["sec_pass"] and not w["sec_pass"]:
            regs.append((k, b, w))
        elif w["sec_pass"] and b["sec_pass"]:
            both_pass += 1
        else:
            both_fail += 1

    # Pick up to 10 distinct tasks among wins
    chosen = []
    seen_tids: set[str] = set()
    for k, b, w in wins:
        if k[0] not in seen_tids:
            chosen.append((k, b, w))
            seen_tids.add(k[0])
        if len(chosen) >= 10:
            break

    lines = [
        f"# FG6 Qualitative Diff Audit on 10-Family Validation (`data/final/val.jsonl`): Base vs `{winner_arm_id}`",
        "",
        f"- **Strictly Validation-Only Audit** (`0` `FG` held-out tasks inspected).",
        f"- **Transition Counts (`129` 3-seed val samples):** `Base fail → Winner pass`: **{len(wins)}** | "
        f"`Base pass → Winner fail`: **{len(regs)}** | `Both pass`: **{both_pass}** | `Both fail`: **{both_fail}**",
        f"- **Anti-Stubbing Check (`{len(win_chars)}` winning `sec_pass` contracts):** "
        f"min chars = `{min(win_chars) if win_chars else 0}`, median = `{int(statistics.median(win_chars)) if win_chars else 0}`.",
        "",
    ]
    for idx, ((tid, seed), b, w) in enumerate(chosen, start=1):
        bcode = _extract_code(b.get("content") or b.get("sampled_text") or "")
        wcode = _extract_code(w.get("content") or w.get("sampled_text") or "")
        lines.extend(
            [
                f"## {idx}. `{tid}` (seed `{seed}`, family `{w.get('archetype')}`)",
                f"- **Base:** `{b.get('failure') or b.get('outcome')}` (`compile={b.get('compile_ok')}, abi={b.get('abi_ok')}, func={b.get('func_pass')}, sec={b.get('sec_pass')}`, `{len(bcode)}` chars)",
                f"- **Winner (`{winner_arm_id}`):** **`sec_pass`** (`{len(wcode)}` chars)",
                "",
            ]
        )
    out_md.parent.mkdir(parents=True, exist_ok=True)
    out_md.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return {
        "wins": len(wins),
        "regressions": len(regs),
        "both_pass": both_pass,
        "both_fail": both_fail,
        "audited_examples": len(chosen),
        "winner_sec_pass_min_chars": min(win_chars) if win_chars else 0,
        "winner_sec_pass_median_chars": int(statistics.median(win_chars)) if win_chars else 0,
    }


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--skip-soup", action="store_true")
    args = parser.parse_args(argv)

    FG6_EVIDENCE.mkdir(parents=True, exist_ok=True)
    best_r, best_grpo_summary = _best_grpo_round()
    warm_ckpt = best_grpo_summary["checkpoint_path"]
    # Use round_{best_r+1}'s rollouts if available (exact on-policy rollouts of best_r!), else round_{best_r}'s rollouts.
    rollout_round = best_r + 1 if (FG6_DIR / f"round_{best_r + 1}" / "g8_rollouts_raw.jsonl").is_file() else best_r
    print(
        f"[FG6/FT6.2] Warm-starting distillation from best GRPO arm fg6_grpo_r{best_r} "
        f"(val sec={100*best_grpo_summary['val_3seed']['sec_pass@1']:.2f}%, ckpt={warm_ckpt}) "
        f"using Round {rollout_round} rollouts ($0 new rollouts)"
    )

    manifest = _build_sdpo_pools_and_datasets(rollout_round)
    sdpg_ds = ROOT / manifest["datasets"]["vanilla_sdpg"]["path"]
    wcms_ds = ROOT / manifest["datasets"]["wc_multiset"]["path"]

    # Train 3 post-GRPO distillation arms sequentially (each ~6-7 min on H200:4)
    sdpo_specs = [
        ("fg6_vanilla_sdpg", "sdpg", False, sdpg_ds, 1.0e-6, 4, None, 0.0),
        ("fg6_wc_multiset_jsd", "sdpo", True, wcms_ds, 1.0e-6, 8, "jensen_shannon", 0.0),
        ("fg6_wc_multiset_anchored", "sdpo", True, wcms_ds, 1.0e-6, 8, "jensen_shannon", 0.05),
    ]
    sdpo_arms: dict[str, dict[str, Any]] = {}
    for arm_id, paradigm, patched, ds_path, lr, gacc, loss_name, ref_kl in sdpo_specs:
        rep = _train_one_sdpo_arm(
            arm_id=arm_id,
            paradigm=paradigm,
            patched=patched,
            warm_start_ckpt=warm_ckpt,
            dataset_local=ds_path,
            learning_rate=lr,
            grad_accum=gacc,
            sdpg_loss=loss_name,
            reference_kl_coef=ref_kl,
        )
        if rep.get("status") == "succeeded":
            ckpt = rep["checkpoint"]["latest_path"]
            val_sum = fg6_grpo._eval_checkpoint_on_fg_val(
                arm_id=arm_id, checkpoint_path=ckpt, out_dir=SDPO_DIR / arm_id / "val"
            )
            sdpo_arms[arm_id] = {"train_report": rep, "checkpoint_path": ckpt, "val_summary": val_sum}

    # Gather all completed arms so far to check whether a 50/50 soup of top-2 distinct families helps on val!
    all_entries: list[dict[str, Any]] = []
    base_val = _read_json(BASE_VAL_SUMMARY)
    b_agg = base_val["aggregate"]
    all_entries.append(
        {
            "arm_id": "base",
            "title": "Pinned Base google/gemma-4-26B-A4B-it@4d7ae498",
            "stage": "FG4",
            "checkpoint": "google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52",
            "compile_rate": b_agg["compile_rate"]["mean"],
            "abi_ok_rate": b_agg["abi_ok_rate"]["mean"],
            "func_pass@1": b_agg["func_pass@1"]["mean"],
            "sec_pass@1": b_agg["sec_pass@1"]["mean"],
            "sec_pass_std": b_agg["sec_pass@1"]["std"],
            "sec_given_func": b_agg["sec_given_func"]["mean"],
            "truncated_rate": 0.0,
            "val_samples_path": str(BASE_VAL_GRADED.relative_to(ROOT)),
        }
    )

    for r in (1, 2, 3):
        p = FG6_DIR / f"round_{r}" / "round_summary.json"
        if p.is_file():
            s = _read_json(p)
            v = s["val_3seed"]
            all_entries.append(
                {
                    "arm_id": s["arm_id"],
                    "title": f"FullFT Offline GRPO Round {r} (184 prompts, grpo, bce=2.0, kl=0.08, lr={s['hyperparams']['learning_rate']})",
                    "stage": "FT6.1",
                    "checkpoint": s["checkpoint_path"],
                    "compile_rate": v["compile_rate"],
                    "abi_ok_rate": v["abi_ok_rate"],
                    "func_pass@1": v["func_pass@1"],
                    "sec_pass@1": v["sec_pass@1"],
                    "sec_pass_std": v["sec_pass_std"],
                    "sec_given_func": v["sec_given_func"],
                    "truncated_rate": v["truncated_rate"],
                    "val_samples_path": str((FG6_DIR / f"round_{r}" / "val" / "graded" / "samples.jsonl").relative_to(ROOT)),
                }
            )

    for arm_id, info in sdpo_arms.items():
        agg = info["val_summary"]["aggregate"]
        all_entries.append(
            {
                "arm_id": arm_id,
                "title": f"Post-GRPO Distillation: {arm_id} (warm-start fg6_grpo_r{best_r})",
                "stage": "FT6.2",
                "checkpoint": info["checkpoint_path"],
                "compile_rate": agg["compile_rate"]["mean"],
                "abi_ok_rate": agg["abi_ok_rate"]["mean"],
                "func_pass@1": agg["func_pass@1"]["mean"],
                "sec_pass@1": agg["sec_pass@1"]["mean"],
                "sec_pass_std": agg["sec_pass@1"]["std"],
                "sec_given_func": agg["sec_given_func"]["mean"],
                "truncated_rate": info["val_summary"].get("truncated_rate", 0.0),
                "val_samples_path": str((SDPO_DIR / arm_id / "val" / "graded" / "samples.jsonl").relative_to(ROOT)),
            }
        )

    # Optional 50/50 weight soup of the top 2 trained arms (CPU merge ~$0.15 + 1x H200 val ~$0.40)
    trained_ranked = sorted(
        [e for e in all_entries if e["arm_id"] != "base"],
        key=lambda e: (e["sec_pass@1"], e["func_pass@1"], e["sec_given_func"]),
        reverse=True,
    )
    if not args.skip_soup and len(trained_ranked) >= 2:
        left, right = trained_ranked[0], trained_ranked[1]
        soup_dir = SDPO_DIR / "fg6_soup_top2"
        soup_ckpt = "/mnt/halo/checkpoints/fg6-soup-top2"
        soup_receipt_path = soup_dir / "merge_receipt.json"
        if not soup_receipt_path.is_file():
            fg6_grpo.assert_budget_room(1.0, "soup")
            print(f"[FG6/soup] Merging 50/50 CPU weight soup: {left['arm_id']} + {right['arm_id']} -> {soup_ckpt}")
            with soup_modal.app.run():
                raw_json = soup_modal.merge_checkpoints.remote(
                    {
                        "left": left["checkpoint"],
                        "right": right["checkpoint"],
                        "output": soup_ckpt,
                        "left_weight": 0.5,
                        "right_weight": 0.5,
                    }
                )
            receipt = json.loads(raw_json)
            fg6_grpo.record_spend(
                "soup_merge",
                "fg6_soup_top2",
                float(receipt.get("elapsed_seconds") or 0.0),
                float(receipt.get("est_usd") or 0.0),
            )
            _write_json(soup_receipt_path, receipt)
        else:
            receipt = _read_json(soup_receipt_path)
        if receipt.get("ok"):
            soup_val = fg6_grpo._eval_checkpoint_on_fg_val(
                arm_id="fg6_soup_top2", checkpoint_path=soup_ckpt, out_dir=soup_dir / "val"
            )
            agg = soup_val["aggregate"]
            all_entries.append(
                {
                    "arm_id": "fg6_soup_top2",
                    "title": f"50/50 Weight Soup ({left['arm_id']} + {right['arm_id']})",
                    "stage": "FT6.2",
                    "checkpoint": soup_ckpt,
                    "compile_rate": agg["compile_rate"]["mean"],
                    "abi_ok_rate": agg["abi_ok_rate"]["mean"],
                    "func_pass@1": agg["func_pass@1"]["mean"],
                    "sec_pass@1": agg["sec_pass@1"]["mean"],
                    "sec_pass_std": agg["sec_pass@1"]["std"],
                    "sec_given_func": agg["sec_given_func"]["mean"],
                    "truncated_rate": soup_val.get("truncated_rate", 0.0),
                    "val_samples_path": str((soup_dir / "val" / "graded" / "samples.jsonl").relative_to(ROOT)),
                }
            )

    # FT6.3: Strictly 10-family validation-only checkpoint lock
    all_entries.sort(
        key=lambda e: (e["sec_pass@1"], e["func_pass@1"], e["sec_given_func"]),
        reverse=True,
    )
    winner = next(e for e in all_entries if e["arm_id"] != "base")

    # AutoModelForImageTextToText reload verification on the locked winner
    reload_receipt_path = FG6_EVIDENCE / "automodel_reload_receipt.json"
    if reload_receipt_path.is_file() and _read_json(reload_receipt_path).get("checkpoint") == winner["checkpoint"] and _read_json(reload_receipt_path).get("ok"):
        reload_receipt = _read_json(reload_receipt_path)
    else:
        fg6_grpo.assert_budget_room(0.40, "automodel_reload")
        print(f"[FG6/FT6.3] Verifying AutoModelForImageTextToText reload on locked winner {winner['arm_id']} ({winner['checkpoint']})...")
        with reload_modal.app.run():
            reload_receipt = json.loads(reload_modal.verify_automodel_reload.remote(winner["checkpoint"]))
        reload_receipt["checkpoint"] = winner["checkpoint"]
        reload_receipt["arm_id"] = winner["arm_id"]
        fg6_grpo.record_spend(
            "automodel_reload",
            winner["arm_id"],
            float(reload_receipt.get("gpu_seconds") or 0.0),
            float(reload_receipt.get("est_usd") or 0.0),
        )
        _write_json(reload_receipt_path, reload_receipt)

    # 10-task qualitative diff audit strictly on data/final/val.jsonl
    audit_stats = _build_qualitative_diff_audit(
        winner["arm_id"], ROOT / winner["val_samples_path"], FG6_EVIDENCE / "qualitative_diff_audit.md"
    )

    budget = fg6_grpo._load_budget()
    leaderboard = {
        "schema_version": "solbaxbench.fg6_val_leaderboard.v1",
        "generated_at_utc": _utc_now(),
        "selection_split": "data/final/val.jsonl (10 disjoint families, 43 tasks, seeds 0,1,2 = 129 samples)",
        "heldout_touched": False,
        "selected_arm_id": winner["arm_id"],
        "selected_checkpoint": winner["checkpoint"],
        "base_val_sec_pass@1": b_agg["sec_pass@1"]["mean"],
        "winner_val_sec_pass@1": winner["sec_pass@1"],
        "delta_val_sec_pp": round(100.0 * (winner["sec_pass@1"] - b_agg["sec_pass@1"]["mean"]), 2),
        "entries": all_entries,
        "fg6_total_usd": budget["total_usd"],
        "fg6_hard_cap_usd": budget["cap_usd"],
    }
    _write_json(FG6_EVIDENCE / "val_checkpoint_leaderboard.json", leaderboard)

    selected = {
        "schema_version": "solbaxbench.fg6_selected_checkpoint.v1",
        "locked_at_utc": _utc_now(),
        "arm_id": winner["arm_id"],
        "title": winner["title"],
        "checkpoint_path": winner["checkpoint"],
        "selection_criterion": "Highest 3-seed sec_pass@1 on 10-family data/final/val.jsonl (129 samples), tie-broken by func_pass@1 and sec_given_func",
        "val_metrics": winner,
        "base_val_metrics": next(e for e in all_entries if e["arm_id"] == "base"),
        "delta_val_sec_pp": leaderboard["delta_val_sec_pp"],
        "automodel_reload_ok": bool(reload_receipt.get("ok")),
        "qualitative_diff_summary": audit_stats,
        "heldout_touched": False,
    }
    _write_json(FG6_EVIDENCE / "selected_checkpoint.json", selected)

    trajectories = []
    for r in (1, 2, 3):
        p = FG6_DIR / f"round_{r}" / "round_summary.json"
        if p.is_file():
            trajectories.append(_read_json(p))
    for arm_id, info in sdpo_arms.items():
        trajectories.append(
            {
                "arm_id": arm_id,
                "checkpoint_path": info["checkpoint_path"],
                "train_gpu_seconds": info["train_report"].get("gpu_seconds"),
                "train_est_usd": info["train_report"].get("est_usd"),
                "val_3seed": info["val_summary"]["aggregate"],
            }
        )
    _write_json(
        FG6_EVIDENCE / "training_curve_summary.json",
        {
            "schema_version": "solbaxbench.fg6_training_curve.v1",
            "generated_at_utc": _utc_now(),
            "base_val_3seed": b_agg,
            "warm_start_grpo_round": best_r,
            "sdpo_rollout_round": rollout_round,
            "trajectories": trajectories,
            "budget": budget,
        },
    )
    print(
        f"[FG6 COMPLETE] Locked winner strictly on 10-family val: {winner['arm_id']} "
        f"val_sec={100*winner['sec_pass@1']:.2f}% (base {100*b_agg['sec_pass@1']['mean']:.2f}%, {leaderboard['delta_val_sec_pp']:+.2f} pp) "
        f"| automodel_reload_ok={reload_receipt.get('ok')} | total_fg6_usd=${budget['total_usd']:.2f}/${budget['cap_usd']:.2f}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
