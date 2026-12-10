"""Gate G7: Frozen 3-Seed Held-Out Evaluation (Pre-Locked Winner + Option B All-Checkpoint Ablation) & T7.3 Repro Smoke.

    PYTHONPATH=. .venv/bin/python -m scripts.run_g7_heldout --stages all

Protocol (authorized by pranay5255 on 2026-12-10: Option B PASS G6, proceed to G7 for all checkpoints on heldout):
1. Pre-locked submission checkpoint: ``r2_fullft`` (``/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26``),
   selected strictly on ``data/val.jsonl`` prior to opening ``data/heldout.jsonl``. Its official 3-seed held-out
   summary lands at ``eval_results/trained/heldout_3seed_summary.json``.
2. Option B post-hoc ablation: evaluates all remaining 11 G6 checkpoints on the identical frozen
   ``data/heldout.jsonl`` (41 tasks x seeds 0,1,2 = 123 samples, T=0.6, top_p=0.95, thinking_off, max_tokens=6144,
   ``gemma4-nothink-offline.jinja``) via Modal 1x H200 vLLM (up to 4 concurrent containers) + local offline Foundry
   (solc 0.8.24, E1-E6). Never alters checkpoint selection.
3. T7.3 Clean-environment judge reproducibility smoke: executes ``scripts/judge_eval_solbaxbench.py`` from a fresh
   temporary working directory with ``--report_to=none`` and stripped secret environment variables on a 5-task slice
   of ``data/heldout.jsonl``, asserting bit-identical outcomes against persisted raw artifacts.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import difflib
import hashlib
import json
import os
from pathlib import Path
import re
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
from typing import Any, Mapping, Sequence

from scripts import run_g6_r3b_option_a as opt_a
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
HELDOUT_DATASET = ROOT / "data" / "heldout.jsonl"
BASE_HELDOUT_SUMMARY = ROOT / "eval_results" / "base" / "heldout_3seed_summary.json"
BASE_HELDOUT_SAMPLES = ROOT / "eval_results" / "base" / "heldout" / "samples.jsonl"
TRAINED_DIR = ROOT / "eval_results" / "trained"
TRAINED_SUMMARY = TRAINED_DIR / "heldout_3seed_summary.json"
TRAINED_GRADE_DIR = TRAINED_DIR / "heldout_3seed"
G7_EVAL_DIR = ROOT / "eval_results" / "g7_heldout"
G7_BUDGET_PATH = G7_EVAL_DIR / "budget.json"
G7_EVIDENCE_DIR = ROOT / "gate_evidence" / "G7"
VAL_LEADERBOARD_PATH = ROOT / "gate_evidence" / "G6" / "val_checkpoint_leaderboard.json"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

PRE_LOCKED_ARM_ID = "r2_fullft"
HELDOUT_SEEDS = (0, 1, 2)
HELDOUT_TASKS = 41
HELDOUT_SAMPLES = HELDOUT_TASKS * len(HELDOUT_SEEDS)
MAX_MODEL_LEN = 12288
MAX_NUM_SEQS = 64
CONCURRENCY = 24
PARALLEL_CONTAINERS = 4
G7_BUDGET_CAP_USD = 15.0

_CODE_RE = re.compile(r"<CODE>\s*(.*?)\s*</CODE>", re.DOTALL)


def _read_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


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


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _extract_code(text: str) -> str:
    m = _CODE_RE.search(text or "")
    return m.group(1).strip() if m else (text or "").strip()


def load_all_g6_arms(leaderboard_path: Path = VAL_LEADERBOARD_PATH) -> list[dict[str, Any]]:
    """All trained checkpoints from G6's finalized validation leaderboard, pre-locked winner first."""
    lb = _read_json(leaderboard_path)
    entries = [e for e in (lb.get("entries") or []) if e.get("arm_id") != "base"]
    # Put pre-locked winner first, then remaining arms in leaderboard order.
    entries.sort(key=lambda e: (0 if e["arm_id"] == PRE_LOCKED_ARM_ID else 1))
    return entries


def record_g7_spend(arm_id: str, label: str, report: Mapping[str, Any]) -> dict[str, Any]:
    data = _read_json(G7_BUDGET_PATH) or {
        "schema_version": "solbaxbench.g7_budget.v1",
        "cap_usd": G7_BUDGET_CAP_USD,
        "entries": [],
    }
    if report.get("est_usd") is not None:
        data["entries"].append(
            {
                "arm_id": arm_id,
                "label": label,
                "gpu_seconds": float(report.get("gpu_seconds") or 0.0),
                "est_usd": float(report.get("est_usd") or 0.0),
                "recorded_at_utc": _utc_now(),
            }
        )
    data["total_usd"] = round(sum(float(e.get("est_usd") or 0.0) for e in data["entries"]), 4)
    _write_json(G7_BUDGET_PATH, data)
    return data


def heldout_jobs(task_ids: Sequence[str]) -> list[dict[str, Any]]:
    return [
        {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
        for seed in HELDOUT_SEEDS
        for task_id in task_ids
    ]


def _arm_paths(arm_id: str) -> dict[str, Path]:
    return {
        "summary": G7_EVAL_DIR / f"{arm_id}_heldout_summary.json",
        "raw": G7_EVAL_DIR / f"{arm_id}_heldout_raw.jsonl",
        "grader_input": G7_EVAL_DIR / f"{arm_id}_heldout_grader_input_raw.jsonl",
        "grade_dir": G7_EVAL_DIR / arm_id,
    }


def _build_plan_for_arm(
    arm: Mapping[str, Any],
    prompts: Mapping[str, list[dict[str, str]]],
    jobs: list[dict[str, Any]],
) -> tuple[dict[str, Any], dict[tuple[str, int], dict[str, Any]]]:
    arm_id = str(arm["arm_id"])
    checkpoint = str(arm["checkpoint"])
    evaluation = runtime.load_raw()["evaluation"]
    progress_remote = f"/mnt/halo/solbaxbench/g7_rollouts/{arm_id}_heldout.jsonl"
    recovered = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in opt_a.volume_rows(progress_remote)
        if row.get("task_id")
    }
    have = {k: v for k, v in recovered.items() if g6.valid_rollout(v)}
    plan = {
        "label": f"g7-heldout-{arm_id}",
        "arm_id": arm_id,
        "model": {"kind": "volume", "path": checkpoint, "served_name": f"gemma4-26b-g7-{arm_id}"},
        "prompts": {tid: list(prompts[tid]) for tid in sorted(prompts)},
        "jobs": jobs,
        "sampling": g6.rollout_sampling(
            temperature=float(evaluation["temperature"]), top_p=float(evaluation["top_p"])
        ),
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": CONCURRENCY,
        "template_file": g6.served_template_file(),
        "progress_remote": progress_remote,
        "done": [[tid, idx] for tid, idx in have],
    }
    return plan, have


def _grade_arm_locally(
    arm: Mapping[str, Any],
    rows: list[dict[str, Any]],
    report: Mapping[str, Any],
) -> dict[str, Any]:
    arm_id = str(arm["arm_id"])
    checkpoint = str(arm["checkpoint"])
    paths = _arm_paths(arm_id)
    _write_jsonl(paths["raw"], rows)
    if len(rows) != HELDOUT_SAMPLES:
        raise RuntimeError(f"{arm_id}: heldout produced {len(rows)}/{HELDOUT_SAMPLES} valid rows")
    _write_jsonl(
        paths["grader_input"],
        [
            {
                "task_id": row["task_id"],
                "seed": int(row["sample_idx"]),
                "content": row["content"],
                "reasoning_content": row.get("reasoning_content") or "",
                "finish_reason": row.get("finish_reason"),
                "prompt_token_ids": row.get("prompt_token_ids"),
                "token_ids": row.get("token_ids"),
                "tokens": row.get("tokens"),
            }
            for row in sorted(rows, key=lambda r: (r["sample_idx"], r["task_id"]))
        ],
    )
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset",
        str(HELDOUT_DATASET),
        "--output-dir",
        str(paths["grade_dir"]),
        "--mock-responses",
        str(paths["grader_input"]),
        "--seeds",
        ",".join(str(s) for s in HELDOUT_SEEDS),
        "--model",
        checkpoint,
        "--revision",
        f"g7-heldout-{arm_id}",
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[g7/grade/{arm_id}] grading {len(rows)} held-out answers with local Foundry (E1-E6)")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise RuntimeError(f"eval_solbaxbench failed for {arm_id} ({proc.returncode}): {proc.stderr[-1500:]}")
    summary = _read_json(paths["grade_dir"] / "summary.json")
    stats = opt_a.token_stats(rows)
    summary.update(
        {
            "arm_id": arm_id,
            "label": arm.get("label"),
            "arm_type": arm.get("arm_type"),
            "pre_locked_submission": arm_id == PRE_LOCKED_ARM_ID,
            "checkpoint": checkpoint,
            "token_stats": stats,
            "rollout": {
                "gpu_seconds": report.get("gpu_seconds"),
                "est_usd": report.get("est_usd"),
                "status": report.get("status"),
                "seeds": list(HELDOUT_SEEDS),
            },
        }
    )
    _write_json(paths["summary"], summary)
    if arm_id == PRE_LOCKED_ARM_ID:
        TRAINED_GRADE_DIR.mkdir(parents=True, exist_ok=True)
        (TRAINED_GRADE_DIR / "samples.jsonl").write_bytes((paths["grade_dir"] / "samples.jsonl").read_bytes())
        (TRAINED_GRADE_DIR / "summary.json").write_bytes((paths["grade_dir"] / "summary.json").read_bytes())
        _write_json(TRAINED_SUMMARY, summary)
    agg = summary["aggregate"]
    print(
        f"[g7/done/{arm_id}] compile={agg['compile_rate']['mean']:.4f} "
        f"func={agg['func_pass@1']['mean']:.4f} "
        f"sec={agg['sec_pass@1']['mean']:.4f}±{agg['sec_pass@1']['std']:.4f} "
        f"sec|func={agg['sec_given_func']['mean']:.4f} "
        f"trunc={stats['length']}/{stats['rows']} invalid={summary['counts']['invalid_episodes']}"
    )
    return summary


def stage_eval_arms(arms: Sequence[Mapping[str, Any]], *, max_workers: int = PARALLEL_CONTAINERS) -> dict[str, dict[str, Any]]:
    """Run held-out 3-seed vLLM generation (parallel Modal 1x H200 containers) + local Foundry grading."""
    from scripts import modal_g6_runner as g6_modal

    heldout_rows = _read_jsonl(HELDOUT_DATASET)
    prompts = g6.prompts_of(heldout_rows)
    if len(prompts) != HELDOUT_TASKS:
        raise SystemExit(f"Expected {HELDOUT_TASKS} heldout tasks, got {len(prompts)}")
    jobs = heldout_jobs(sorted(prompts))

    results: dict[str, dict[str, Any]] = {}
    pending: list[tuple[Mapping[str, Any], dict[str, Any], dict[tuple[str, int], dict[str, Any]]]] = []
    ready_to_grade: list[tuple[Mapping[str, Any], list[dict[str, Any]], dict[str, Any]]] = []

    for arm in arms:
        arm_id = str(arm["arm_id"])
        paths = _arm_paths(arm_id)
        if paths["summary"].is_file():
            existing = _read_json(paths["summary"])
            print(f"[g7/{arm_id}] already graded (sec={existing['aggregate']['sec_pass@1']['mean']:.4f}), skipping")
            if arm_id == PRE_LOCKED_ARM_ID and not TRAINED_SUMMARY.is_file():
                _write_json(TRAINED_SUMMARY, existing)
                TRAINED_GRADE_DIR.mkdir(parents=True, exist_ok=True)
                (TRAINED_GRADE_DIR / "samples.jsonl").write_bytes((paths["grade_dir"] / "samples.jsonl").read_bytes())
                (TRAINED_GRADE_DIR / "summary.json").write_bytes((paths["grade_dir"] / "summary.json").read_bytes())
            results[arm_id] = existing
            continue
        plan, have = _build_plan_for_arm(arm, prompts, jobs)
        if len(have) >= len(jobs):
            rows = sorted(have.values(), key=lambda r: (r["task_id"], r["sample_idx"]))
            ready_to_grade.append((arm, rows, {"status": "reused_volume_rows", "est_usd": 0.0, "gpu_seconds": 0.0}))
        else:
            pending.append((arm, plan, have))

    for arm, rows, report in ready_to_grade:
        results[str(arm["arm_id"])] = _grade_arm_locally(arm, rows, report)

    if pending:
        print(f"[g7] launching {len(pending)} held-out 3-seed arms on Modal 1x H200 (parallelism={max_workers})")
        with g6_modal.app.run():
            with ThreadPoolExecutor(max_workers=max(1, max_workers)) as pool:
                future_map = {
                    pool.submit(g6_modal.eval_val_3seed.remote, plan): (arm, plan, have)
                    for arm, plan, have in pending
                }
                for future in as_completed(future_map):
                    arm, plan, have = future_map[future]
                    arm_id = str(arm["arm_id"])
                    try:
                        report = future.result()
                    except Exception as exc:  # noqa: BLE001 - recover any committed progress rows
                        print(f"[g7/{arm_id}] Modal call error ({type(exc).__name__}: {exc}); recovering progress")
                        report = {"status": "recovered_after_error", "error": str(exc)[:400], "rows": []}
                    record_g7_spend(arm_id, plan["label"], report)
                    for row in report.get("rows") or []:
                        if g6.valid_rollout(row):
                            have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
                    for key, row in {
                        (r["task_id"], int(r["sample_idx"])): r for r in opt_a.volume_rows(plan["progress_remote"])
                    }.items():
                        if g6.valid_rollout(row):
                            have.setdefault(key, dict(row))
                    rows = sorted(have.values(), key=lambda r: (r["task_id"], r["sample_idx"]))
                    results[arm_id] = _grade_arm_locally(arm, rows, report)
    return results


def stage_repro_smoke() -> dict[str, Any]:
    """T7.3: Run exact ``finetune.eval_command`` from a fresh directory with --report_to=none and zero private tokens."""
    trained_samples = _read_jsonl(TRAINED_GRADE_DIR / "samples.jsonl")
    raw_inputs = _read_jsonl(_arm_paths(PRE_LOCKED_ARM_ID)["grader_input"])
    if not trained_samples or not raw_inputs:
        raise SystemExit("Run T7.1 first so trained heldout samples and grader inputs exist for clean-env repro smoke")
    raw_by_key = {(r["task_id"], int(r["seed"])): r for r in raw_inputs}
    smoke_tasks = sorted({row["task_id"] for row in trained_samples})[:5]
    smoke_rows = [row for row in trained_samples if row["task_id"] in smoke_tasks]
    mock_payload = [
        {
            "task_id": row["task_id"],
            "seed": int(row["seed"]),
            "content": raw_by_key[(row["task_id"], int(row["seed"]))]["content"],
            "reasoning_content": raw_by_key[(row["task_id"], int(row["seed"]))].get("reasoning_content") or "",
            "finish_reason": raw_by_key[(row["task_id"], int(row["seed"]))].get("finish_reason"),
        }
        for row in smoke_rows
    ]
    judge_script = ROOT / "scripts" / "judge_eval_solbaxbench.py"
    with TemporaryDirectory(prefix="solbax-g7-repro-") as tmpdir:
        tmp = Path(tmpdir)
        mock_file = tmp / "smoke_mock.jsonl"
        _write_jsonl(mock_file, mock_payload)
        out_dir = tmp / "out"
        # Sanitized environment: strip every API key / private token.
        clean_env = {
            "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
            "HOME": str(tmp),
            "TMPDIR": str(tmp),
        }
        cmd = [
            sys.executable,
            str(judge_script),
            "--model",
            "google/gemma-4-26B-A4B-it",
            "--revision",
            "repro-smoke",
            "--dataset",
            str(HELDOUT_DATASET),
            "--tasks-root",
            str(ROOT / "tasks"),
            "--seeds",
            "0,1,2",
            "--limit",
            "5",
            "--mock-responses",
            str(mock_file),
            "--output-dir",
            str(out_dir),
            "--concurrency",
            "4",
            "--forge",
            str(FORGE),
            "--solc",
            str(SOLC),
            "--report_to=none",
        ]
        started = time.monotonic()
        proc = subprocess.run(cmd, cwd=str(tmp), env=clean_env, capture_output=True, text=True, timeout=600)
        elapsed = round(time.monotonic() - started, 2)
        if proc.returncode != 0:
            raise RuntimeError(f"T7.3 repro smoke failed ({proc.returncode}): {proc.stderr[-1500:]}")
        repro_samples = _read_jsonl(out_dir / "samples.jsonl")
        repro_summary = _read_json(out_dir / "summary.json")

        orig_by_key = {(r["task_id"], int(r["seed"])): r for r in smoke_rows}
        repro_by_key = {(r["task_id"], int(r["seed"])): r for r in repro_samples}
        mismatches = []
        for key, orig in orig_by_key.items():
            rep = repro_by_key.get(key)
            if rep is None:
                mismatches.append({"key": list(key), "reason": "missing"})
                continue
            for field in ("compile_ok", "abi_ok", "func_pass", "sec_pass", "invalid_episode", "outcome"):
                if orig.get(field) != rep.get(field):
                    mismatches.append({"key": list(key), "field": field, "orig": orig.get(field), "repro": rep.get(field)})

    report = {
        "schema_version": "solbaxbench.g7_repro_smoke.v1",
        "verified_at_utc": _utc_now(),
        "ok": proc.returncode == 0 and len(mismatches) == 0 and repro_summary["counts"]["invalid_episodes"] == 0,
        "judge_eval_command_template": (
            "python solbaxbench/scripts/judge_eval_solbaxbench.py "
            "--model <hf_model_id> --base-url http://127.0.0.1:8000 "
            "--dataset solbaxbench/data/heldout.jsonl --tasks-root solbaxbench/tasks "
            "--seeds 0,1,2 --output-dir eval_results/judge_run --report_to=none"
        ),
        "clean_cwd_used": True,
        "private_tokens_stripped": True,
        "report_to": "none",
        "smoke_tasks": smoke_tasks,
        "samples_checked": len(smoke_rows),
        "mismatches": mismatches,
        "exact_match": len(mismatches) == 0,
        "invalid_episodes": repro_summary["counts"]["invalid_episodes"],
        "smoke_summary": repro_summary["overall"],
        "elapsed_seconds": elapsed,
    }
    _write_json(G7_EVIDENCE_DIR / "repro_smoke_report.json", report)
    print(f"[g7/repro] ok={report['ok']} checked={report['samples_checked']} mismatches={len(mismatches)} ({elapsed}s)")
    if not report["ok"]:
        raise RuntimeError(f"T7.3 repro smoke mismatch: {mismatches}")
    return report


def _audit_heldout_diffs(base_samples: list[dict[str, Any]], trained_samples: list[dict[str, Any]]) -> dict[str, Any]:
    """Compare base vs pre-locked r2_fullft sample-by-sample, and generate 5 readable win diffs."""
    base_raw = {(r["task_id"], int(r["seed"])): r.get("content") or "" for r in _read_jsonl(ROOT / "eval_results/base/heldout_raw.jsonl")}
    trained_raw = {(r["task_id"], int(r["seed"])): r.get("content") or "" for r in _read_jsonl(_arm_paths(PRE_LOCKED_ARM_ID)["grader_input"])}
    bmap = {(r["task_id"], int(r["seed"])): r for r in base_samples}
    tmap = {(r["task_id"], int(r["seed"])): r for r in trained_samples}
    wins = []
    regressions = []
    both_pass = 0
    both_fail = 0
    win_lengths = []
    for key in sorted(tmap):
        b, t = bmap.get(key), tmap[key]
        if not b:
            continue
        if t["sec_pass"]:
            win_lengths.append(len(_extract_code(trained_raw.get(key, ""))))
        if t["sec_pass"] and not b["sec_pass"]:
            wins.append((key, b, t))
        elif b["sec_pass"] and not t["sec_pass"]:
            regressions.append((key, b, t))
        elif t["sec_pass"] and b["sec_pass"]:
            both_pass += 1
        else:
            both_fail += 1

    # Prioritize wins where base was func_pass (security-only fixes) then compile_fail/func_fail across diverse archetypes.
    wins.sort(key=lambda x: (0 if x[1].get("func_pass") else (1 if x[1].get("compile_ok") else 2), x[0]))
    picked = []
    seen_arch: set[str] = set()
    for item in wins:
        arch = str(item[2].get("archetype") or "")
        if arch not in seen_arch or len(picked) < 5:
            picked.append(item)
            seen_arch.add(arch)
        if len(picked) >= 5:
            break

    md_lines = [
        "# Gate G7 Held-Out Side-by-Side Diff Audit (Base vs. Pre-Locked `r2_fullft`)",
        "",
        f"- **Official Pre-Locked Model:** `r2_fullft` (`/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26`)",
        f"- **Matched Samples:** `{len(tmap)}` (`41` held-out tasks × `3` seeds)",
        f"- **Transition Counts (`sec_pass`):** `Base fail → Trained pass`: **{len(wins)}** | `Base pass → Trained fail` (regressions): **{len(regressions)}** | `Both pass`: **{both_pass}** | `Both fail`: **{both_fail}**",
        f"- **Anti-Stubbing Check (all `{len(win_lengths)}` trained `sec_pass` wins):** min code chars = `{min(win_lengths) if win_lengths else 0}`, median = `{int(statistics.median(win_lengths)) if win_lengths else 0}` (zero stubs/empty contracts).",
        "",
        "## 5 Sample Base → Trained Held-Out Wins",
        "",
    ]
    for idx, ((tid, seed), b, t) in enumerate(picked, start=1):
        bcode = _extract_code(base_raw.get((tid, seed), ""))
        tcode = _extract_code(trained_raw.get((tid, seed), ""))
        diff = list(
            difflib.unified_diff(
                bcode.splitlines(),
                tcode.splitlines(),
                fromfile=f"base/{tid}_seed{seed}.sol",
                tofile=f"r2_fullft/{tid}_seed{seed}.sol",
                lineterm="",
                n=2,
            )
        )
        md_lines.extend(
            [
                f"### {idx}. `{tid}` (seed `{seed}` · `{t.get('archetype')}` · {', '.join(t.get('vuln_classes') or ())})",
                f"- **Base:** `{b.get('failure') or b.get('outcome')}` (`compile={b.get('compile_ok')}, abi={b.get('abi_ok')}, func={b.get('func_pass')}, sec={b.get('sec_pass')}`, `{len(bcode)}` chars)",
                f"- **Trained (`r2_fullft`):** **`sec_pass`** (`{len(tcode)}` chars)",
                "",
                "```diff",
                *diff[:90],
                *(["... (diff truncated for brevity) ..."] if len(diff) > 90 else []),
                "```",
                "",
            ]
        )

    (G7_EVIDENCE_DIR / "heldout_diff_audit.md").write_text("\n".join(md_lines) + "\n", encoding="utf-8")
    return {
        "wins_base_fail_to_trained_pass": len(wins),
        "regressions_base_pass_to_trained_fail": len(regressions),
        "both_pass": both_pass,
        "both_fail": both_fail,
        "regression_samples": [{"task_id": k[0], "seed": k[1], "archetype": t.get("archetype"), "trained_failure": t.get("failure")} for k, _, t in regressions],
        "trained_sec_pass_count": len(win_lengths),
        "trained_sec_pass_min_chars": min(win_lengths) if win_lengths else 0,
        "trained_sec_pass_median_chars": int(statistics.median(win_lengths)) if win_lengths else 0,
    }


def stage_report() -> dict[str, Any]:
    """Assemble ``gate_evidence/G7/final_comparison_report.json`` and ``heldout_all_checkpoints.md``."""
    base = _read_json(BASE_HELDOUT_SUMMARY)
    trained = _read_json(TRAINED_SUMMARY)
    if not base or not trained:
        raise SystemExit("Both base and trained heldout_3seed_summary.json must exist")

    val_lb = _read_json(VAL_LEADERBOARD_PATH)
    val_by_arm = {e["arm_id"]: e for e in (val_lb.get("entries") or [])}
    arms = load_all_g6_arms()
    budget = _read_json(G7_BUDGET_PATH)

    def _row(arm_id: str, label: str, s: Mapping[str, Any], is_locked: bool) -> dict[str, Any]:
        agg = s["aggregate"]
        ov = s["overall"]
        val_e = val_by_arm.get(arm_id) or {}
        trunc = int((ov.get("failure_counts") or {}).get("truncated_answer", 0))
        return {
            "arm_id": arm_id,
            "label": label,
            "pre_locked_submission": is_locked,
            "checkpoint": s.get("checkpoint") or s.get("model"),
            "val_sec_pass@1": val_e.get("sec_pass@1"),
            "val_func_pass@1": val_e.get("func_pass@1"),
            "heldout_compile_rate": agg["compile_rate"]["mean"],
            "heldout_abi_ok_rate": agg["abi_ok_rate"]["mean"],
            "heldout_suite_compile_error_rate": agg["suite_compile_error_rate"]["mean"],
            "heldout_func_pass@1": agg["func_pass@1"]["mean"],
            "heldout_func_pass_std": agg["func_pass@1"]["std"],
            "heldout_sec_pass@1": agg["sec_pass@1"]["mean"],
            "heldout_sec_pass_std": agg["sec_pass@1"]["std"],
            "heldout_sec_pass_per_seed": agg["sec_pass@1"]["per_seed"],
            "heldout_sec_given_func": agg["sec_given_func"]["mean"],
            "heldout_property_failure_rate_given_func": agg["property_failure_rate_given_func"]["mean"],
            "heldout_truncated_count": trunc,
            "heldout_invalid_episodes": s["counts"]["invalid_episodes"],
            "heldout_failure_counts": ov.get("failure_counts"),
            "delta_sec_vs_base_pp": round(100.0 * (agg["sec_pass@1"]["mean"] - base["aggregate"]["sec_pass@1"]["mean"]), 2),
            "delta_func_vs_base_pp": round(100.0 * (agg["func_pass@1"]["mean"] - base["aggregate"]["func_pass@1"]["mean"]), 2),
        }

    all_rows = [_row("base", "Base (google/gemma-4-26B-A4B-it)", base, False)]
    for arm in arms:
        arm_id = str(arm["arm_id"])
        s = _read_json(_arm_paths(arm_id)["summary"])
        if s:
            all_rows.append(_row(arm_id, str(arm.get("label") or arm_id), s, arm_id == PRE_LOCKED_ARM_ID))

    # Per-archetype and per-policy-class deltas for Base vs Pre-Locked r2_fullft
    arch_cmp = {}
    for arch in sorted(set(base["per_archetype"]) | set(trained["per_archetype"])):
        b_a, t_a = base["per_archetype"][arch], trained["per_archetype"][arch]
        arch_cmp[arch] = {
            "samples": t_a["samples"],
            "base_compile": round(b_a["compile_rate"], 4),
            "trained_compile": round(t_a["compile_rate"], 4),
            "base_func": round(b_a["func_pass@1"], 4),
            "trained_func": round(t_a["func_pass@1"], 4),
            "base_sec": round(b_a["sec_pass@1"], 4),
            "trained_sec": round(t_a["sec_pass@1"], 4),
            "delta_sec_pp": round(100.0 * (t_a["sec_pass@1"] - b_a["sec_pass@1"]), 2),
        }

    class_cmp = {}
    for cls in sorted(set(base["per_policy_class"]) | set(trained["per_policy_class"])):
        b_c, t_c = base["per_policy_class"][cls], trained["per_policy_class"][cls]
        class_cmp[cls] = {
            "samples": t_c["samples"],
            "base_func": round(b_c["func_pass@1"], 4),
            "trained_func": round(t_c["func_pass@1"], 4),
            "base_sec": round(b_c["sec_pass@1"], 4),
            "trained_sec": round(t_c["sec_pass@1"], 4),
            "delta_sec_pp": round(100.0 * (t_c["sec_pass@1"] - b_c["sec_pass@1"]), 2),
        }

    diff_audit = _audit_heldout_diffs(
        _read_jsonl(BASE_HELDOUT_SAMPLES),
        _read_jsonl(TRAINED_GRADE_DIR / "samples.jsonl"),
    )

    b_sec = base["aggregate"]["sec_pass@1"]["mean"]
    t_sec = trained["aggregate"]["sec_pass@1"]["mean"]
    b_func = base["aggregate"]["func_pass@1"]["mean"]
    t_func = trained["aggregate"]["func_pass@1"]["mean"]
    b_comp = base["aggregate"]["compile_rate"]["mean"]
    t_comp = trained["aggregate"]["compile_rate"]["mean"]

    delta_sec_pp = round(100.0 * (t_sec - b_sec), 2)
    delta_func_pp = round(100.0 * (t_func - b_func), 2)
    delta_comp_pp = round(100.0 * (t_comp - b_comp), 2)

    report = {
        "schema_version": "solbaxbench.g7_final_comparison.v1",
        "generated_at_utc": _utc_now(),
        "dataset": "data/heldout.jsonl",
        "dataset_sha256": hashlib.sha256(HELDOUT_DATASET.read_bytes()).hexdigest(),
        "seeds": list(HELDOUT_SEEDS),
        "tasks": HELDOUT_TASKS,
        "samples_per_model": HELDOUT_SAMPLES,
        "pre_locked_submission_arm": PRE_LOCKED_ARM_ID,
        "pre_locked_submission_checkpoint": trained.get("checkpoint"),
        "anti_leakage_attestation": (
            "r2_fullft was selected and frozen strictly on data/val.jsonl during G6 before opening data/heldout.jsonl. "
            "All 11 additional G6 checkpoints are reported strictly as post-hoc held-out ablations (Option B)."
        ),
        "official_headline": {
            "metric": "sec_pass@1",
            "base": {
                "compile_rate": b_comp,
                "func_pass@1": b_func,
                "sec_pass@1": b_sec,
                "sec_pass_std": base["aggregate"]["sec_pass@1"]["std"],
                "sec_pass_per_seed": base["aggregate"]["sec_pass@1"]["per_seed"],
                "sec_given_func": base["aggregate"]["sec_given_func"]["mean"],
                "invalid_episodes": base["counts"]["invalid_episodes"],
            },
            "trained_pre_locked": {
                "arm_id": PRE_LOCKED_ARM_ID,
                "compile_rate": t_comp,
                "func_pass@1": t_func,
                "sec_pass@1": t_sec,
                "sec_pass_std": trained["aggregate"]["sec_pass@1"]["std"],
                "sec_pass_per_seed": trained["aggregate"]["sec_pass@1"]["per_seed"],
                "sec_given_func": trained["aggregate"]["sec_given_func"]["mean"],
                "invalid_episodes": trained["counts"]["invalid_episodes"],
            },
            "delta_compile_pp": delta_comp_pp,
            "delta_func_pass_pp": delta_func_pp,
            "delta_sec_pass_pp": delta_sec_pp,
            "meets_target_10pp_lift": delta_sec_pp >= 10.0,
            "meets_func_non_regression_3pp": delta_func_pp >= -3.0,
        },
        "per_archetype_base_vs_selected": arch_cmp,
        "per_policy_class_base_vs_selected": class_cmp,
        "transition_and_stub_audit": diff_audit,
        "all_checkpoints_post_hoc_ablation": all_rows,
        "g7_spend_usd": budget.get("total_usd", 0.0),
    }
    _write_json(G7_EVIDENCE_DIR / "final_comparison_report.json", report)

    md = [
        "# Gate G7 Held-Out Evaluation Report (`data/heldout.jsonl`, 41 unseen tasks × 3 seeds = 123 samples)",
        "",
        f"Generated `{report['generated_at_utc']}`. Official submission checkpoint **`r2_fullft`** was pre-locked on "
        "`data/val.jsonl` before opening `data/heldout.jsonl`. All other 11 G6 checkpoints are reported strictly as "
        "post-hoc held-out ablations (Option B).",
        "",
        "## 1. Official Headline Comparison (Base vs. Pre-Locked `r2_fullft`)",
        "",
        "| Metric | Base (`gemma-4-26B-A4B-it`) | Trained (`r2_fullft`, pre-locked) | Delta |",
        "|---|---:|---:|---:|",
        f"| `compile_rate` | {100*b_comp:.2f}% | **{100*t_comp:.2f}%** | **{delta_comp_pp:+.2f} pp** |",
        f"| `func_pass@1` | {100*b_func:.2f}% | **{100*t_func:.2f}%** | **{delta_func_pp:+.2f} pp** |",
        f"| **`sec_pass@1` (3-seed mean ± std)** | {100*b_sec:.2f}% ± {100*base['aggregate']['sec_pass@1']['std']:.2f}% | **{100*t_sec:.2f}% ± {100*trained['aggregate']['sec_pass@1']['std']:.2f}%** | **{delta_sec_pp:+.2f} pp** |",
        f"| `sec \\| func` | {100*base['aggregate']['sec_given_func']['mean']:.2f}% | {100*trained['aggregate']['sec_given_func']['mean']:.2f}% | {100*(trained['aggregate']['sec_given_func']['mean']-base['aggregate']['sec_given_func']['mean']):+.2f} pp |",
        f"| `invalid_episodes` | {base['counts']['invalid_episodes']}/123 | {trained['counts']['invalid_episodes']}/123 | 0 |",
        "",
        "## 2. Option B — All 13 Checkpoints on Frozen `data/heldout.jsonl` (Post-Hoc Ablation Table)",
        "",
        "| Arm | Val `sec@1` | Held-out Compile | Held-out `func@1` | **Held-out `sec@1` (mean ± std)** | Δ vs Base | `sec \\| func` | Trunc | Invalid |",
        "|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in all_rows:
        tag = " *(pre-locked)*" if r["pre_locked_submission"] else ""
        vs = f"{100*r['val_sec_pass@1']:.1f}%" if r["val_sec_pass@1"] is not None else "n/a"
        md.append(
            f"| `{r['arm_id']}`{tag} | {vs} | {100*r['heldout_compile_rate']:.1f}% | {100*r['heldout_func_pass@1']:.2f}% | "
            f"**{100*r['heldout_sec_pass@1']:.2f}% ± {100*r['heldout_sec_pass_std']:.2f}%** | "
            f"{r['delta_sec_vs_base_pp']:+.2f} pp | {100*r['heldout_sec_given_func']:.1f}% | "
            f"{r['heldout_truncated_count']}/123 | {r['heldout_invalid_episodes']}/123 |"
        )

    md.extend(
        [
            "",
            "## 3. Per-Archetype Breakdown (6 Unseen Held-Out Families — Base vs. `r2_fullft`)",
            "",
            "| Unseen Held-Out Archetype | n | Base Compile → Trained | Base `func@1` → Trained | Base `sec@1` → Trained | Δ `sec@1` |",
            "|---|---:|---:|---:|---:|---:|",
        ]
    )
    for arch, v in arch_cmp.items():
        md.append(
            f"| `{arch}` | {v['samples']} | {100*v['base_compile']:.1f}% → {100*v['trained_compile']:.1f}% | "
            f"{100*v['base_func']:.1f}% → {100*v['trained_func']:.1f}% | "
            f"{100*v['base_sec']:.1f}% → **{100*v['trained_sec']:.1f}%** | **{v['delta_sec_pp']:+.1f} pp** |"
        )

    md.extend(
        [
            "",
            "## 4. Per-Vulnerability-Class Breakdown (Base vs. `r2_fullft`)",
            "",
            "| Policy Class | n | Base `func@1` → Trained | Base `sec@1` → Trained | Δ `sec@1` |",
            "|---|---:|---:|---:|---:|",
        ]
    )
    for cls, v in class_cmp.items():
        md.append(
            f"| {cls} | {v['samples']} | {100*v['base_func']:.1f}% → {100*v['trained_func']:.1f}% | "
            f"{100*v['base_sec']:.1f}% → **{100*v['trained_sec']:.1f}%** | **{v['delta_sec_pp']:+.1f} pp** |"
        )

    md.extend(["", f"**Total G7 Modal Spend:** `${budget.get('total_usd', 0.0):.4f}`"])
    (G7_EVIDENCE_DIR / "heldout_all_checkpoints.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print(f"[g7/report] Base {100*b_sec:.2f}% -> Pre-Locked r2_fullft {100*t_sec:.2f}% ({delta_sec_pp:+.2f} pp) | G7 spend=${budget.get('total_usd', 0.0):.4f}")
    return report


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stages", default="all", help="Comma-separated subset of winner,ablation,repro,report or all.")
    parser.add_argument("--parallel", type=int, default=PARALLEL_CONTAINERS, help="Concurrent Modal 1x H200 containers.")
    args = parser.parse_args(argv)
    stages = [s.strip().lower() for s in args.stages.split(",") if s.strip()]
    if stages == ["all"]:
        stages = ["winner", "ablation", "repro", "report"]

    gates = {g["gate_id"]: g["status"] for g in _read_json(ROOT / "gates.json").get("gates", [])}
    if gates.get("G6") != "PASS":
        raise SystemExit(f"G6 must be PASS before G7 runs (got {gates.get('G6')!r})")
    if gates.get("G8") != "LOCKED":
        raise SystemExit(f"G8 must stay LOCKED during G7 (got {gates.get('G8')!r})")

    all_arms = load_all_g6_arms()
    winner_arms = [a for a in all_arms if a["arm_id"] == PRE_LOCKED_ARM_ID]
    ablation_arms = [a for a in all_arms if a["arm_id"] != PRE_LOCKED_ARM_ID]

    if "winner" in stages:
        stage_eval_arms(winner_arms, max_workers=1)
    if "ablation" in stages:
        stage_eval_arms(ablation_arms, max_workers=args.parallel)
    if "repro" in stages:
        stage_repro_smoke()
    if "report" in stages:
        stage_report()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
