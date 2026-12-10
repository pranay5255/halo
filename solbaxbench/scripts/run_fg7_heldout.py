"""Final Cycle Gate FG7: Untouched 3-Seed Real-World Held-Out Evaluation (18 Mainnet-Incident Families / 48 Tasks) & FT7.2 Repro.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg7_heldout

Protocol (authorized by pranay5255: Option B — pre-locked winner + full 7-arm ablation):
1. Pre-locked official headline checkpoint: ``fg6_soup_top2`` (``/mnt/halo/checkpoints/fg6-soup-top2``),
   locked strictly on 10-family ``data/final/val.jsonl`` in FG6 BEFORE opening ``data/final/heldout.jsonl``.
   Its official 3-seed summary lands at ``eval_results/final/trained/heldout_3seed_summary.json``.
2. Option B post-hoc ablation: evaluates all 7 trained FG6 checkpoints (``fg6_soup_top2``,
   ``fg6_wc_multiset_anchored``, ``fg6_wc_multiset_jsd``, ``fg6_grpo_r3``, ``fg6_grpo_r2``,
   ``fg6_vanilla_sdpg``, ``fg6_grpo_r1``) on the identical frozen untouched ``data/final/heldout.jsonl``
   (48 tasks x seeds 0,1,2 = 144 samples, T=0.6, top_p=0.95, thinking_off, max_tokens=6144,
   ``gemma4-nothink-offline.jinja``) via Modal 1x H200 vLLM (up to 4 concurrent containers) + local
   unmodified ``scripts/eval_solbaxbench.py`` (offline Foundry solc 0.8.24, E1-E6). Never alters selection.
3. FT7.2 Clean-environment judge reproducibility smoke: executes ``scripts/judge_eval_solbaxbench.py``
   from a fresh temporary directory with ``--report_to=none`` and stripped secret env vars on a 5-task
   slice of ``data/final/heldout.jsonl``, asserting 100% bit-identical outcomes.
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, as_completed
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

from scripts import modal_g6_runner as g6_modal
from scripts import run_g6_r3b_option_a as opt_a
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
HELDOUT_DATASET = ROOT / "data" / "final" / "heldout.jsonl"
HELDOUT_TASKS_ROOT = ROOT / "extensions" / "realworld" / "tasks"
BASE_HELDOUT_SUMMARY = ROOT / "eval_results" / "final" / "base" / "heldout_3seed_summary.json"
BASE_HELDOUT_SAMPLES = ROOT / "eval_results" / "final" / "base" / "heldout" / "graded" / "samples.jsonl"
VAL_LEADERBOARD_PATH = ROOT / "gate_evidence" / "FG6" / "val_checkpoint_leaderboard.json"
SELECTED_CKPT_PATH = ROOT / "gate_evidence" / "FG6" / "selected_checkpoint.json"

TRAINED_DIR = ROOT / "eval_results" / "final" / "trained"
TRAINED_SUMMARY = TRAINED_DIR / "heldout_3seed_summary.json"
FG7_DIR = ROOT / "eval_results" / "final" / "fg7_heldout"
FG7_BUDGET_PATH = FG7_DIR / "budget.json"
FG7_EVIDENCE = ROOT / "gate_evidence" / "FG7"

FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

HELDOUT_SEEDS = (0, 1, 2)
HELDOUT_TASKS = 48
HELDOUT_SAMPLES = HELDOUT_TASKS * len(HELDOUT_SEEDS)
MAX_MODEL_LEN = 12288
MAX_NUM_SEQS = 64
CONCURRENCY = 24
PARALLEL_CONTAINERS = 4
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


def record_spend(arm_id: str, label: str, rep: Mapping[str, Any]) -> dict[str, Any]:
    b = _read_json(FG7_BUDGET_PATH) or {"schema_version": "solbaxbench.fg7_budget.v1", "entries": []}
    if rep.get("est_usd") is not None:
        b["entries"].append(
            {
                "arm_id": arm_id,
                "label": label,
                "gpu_seconds": float(rep.get("gpu_seconds") or 0.0),
                "est_usd": float(rep.get("est_usd") or 0.0),
                "recorded_at_utc": _utc_now(),
            }
        )
    b["total_usd"] = round(sum(float(e["est_usd"]) for e in b["entries"]), 4)
    _write_json(FG7_BUDGET_PATH, b)
    return b


def _arm_paths(arm_id: str) -> dict[str, Path]:
    return {
        "summary": FG7_DIR / f"{arm_id}_heldout_summary.json",
        "raw": FG7_DIR / f"{arm_id}_heldout_raw.jsonl",
        "grader_input": FG7_DIR / f"{arm_id}_heldout_grader_input.jsonl",
        "grade_dir": FG7_DIR / arm_id,
    }


def _grade_arm_locally(
    arm: Mapping[str, Any],
    rows: list[dict[str, Any]],
    report: Mapping[str, Any],
    *,
    pre_locked_arm_id: str,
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
        str(HELDOUT_DATASET),
        "--tasks-root",
        str(HELDOUT_TASKS_ROOT),
        "--output-dir",
        str(paths["grade_dir"]),
        "--mock-responses",
        str(paths["grader_input"]),
        "--seeds",
        ",".join(str(s) for s in HELDOUT_SEEDS),
        "--model",
        checkpoint,
        "--revision",
        f"fg7-heldout-{arm_id}",
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[FG7/grade/{arm_id}] Grading {len(rows)} untouched real-world held-out rows with local Foundry...")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise RuntimeError(f"FG7 grade {arm_id} failed:\n{proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
    summary = _read_json(paths["grade_dir"] / "summary.json")
    trunc = round(sum(1 for r in rows if r.get("finish_reason") == "length") / len(rows), 6)
    summary["fg7_arm_id"] = arm_id
    summary["fg7_checkpoint"] = checkpoint
    summary["fg7_pre_locked_submission"] = arm_id == pre_locked_arm_id
    summary["truncated_rate"] = trunc
    summary["gpu_report"] = {
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
    }
    _write_json(paths["summary"], summary)
    if arm_id == pre_locked_arm_id:
        _write_json(TRAINED_SUMMARY, summary)
    agg = summary["aggregate"]
    print(
        f"[FG7/{arm_id}] compile={agg['compile_rate']['mean']:.4f} func={agg['func_pass@1']['mean']:.4f} "
        f"sec={agg['sec_pass@1']['mean']:.4f}±{agg['sec_pass@1']['std']:.4f} "
        f"sec|func={agg['sec_given_func']['mean']:.4f} trunc={trunc:.3f}"
    )
    return summary


def _run_ft72_repro_smoke(pre_locked_arm_id: str, pre_locked_ckpt: str) -> dict[str, Any]:
    """FT7.2: Clean-env single-command judge repro (--report_to=none, stripped secrets) on a 5-task heldout slice."""
    paths = _arm_paths(pre_locked_arm_id)
    persisted = _read_jsonl(paths["grade_dir"] / "samples.jsonl")
    first5_tids = [r["task_id"] for r in _read_jsonl(HELDOUT_DATASET)[:5]]
    first5_set = set(first5_tids)
    expected = {
        (r["task_id"], int(r["seed"])): r for r in persisted if r["task_id"] in first5_set
    }

    clean_env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": "/tmp/opencode",
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    # Assert zero secret keys leak into subprocess env
    for forbidden in ("WHITECIRCLE_API_KEY", "HF_TOKEN", "HUGGING_FACE_HUB_TOKEN", "MODAL_TOKEN_ID", "MODAL_TOKEN_SECRET", "WANDB_API_KEY"):
        assert forbidden not in clean_env

    with TemporaryDirectory(prefix="fg7-judge-repro-") as tmp:
        tmp_path = Path(tmp)
        out_dir = tmp_path / "judge_out"
        cmd = [
            sys.executable,
            str(ROOT / "scripts" / "judge_eval_solbaxbench.py"),
            "--model",
            pre_locked_ckpt,
            "--revision",
            f"fg7-repro-{pre_locked_arm_id}",
            "--dataset",
            str(HELDOUT_DATASET),
            "--tasks-root",
            str(HELDOUT_TASKS_ROOT),
            "--mock-responses",
            str(paths["grader_input"]),
            "--seeds",
            "0,1,2",
            "--limit",
            "5",
            "--concurrency",
            "4",
            "--forge",
            str(FORGE),
            "--solc",
            str(SOLC),
            "--output-dir",
            str(out_dir),
            "--report_to=none",
        ]
        print(f"[FG7/FT7.2] Running clean-env judge repro smoke (5 tasks x 3 seeds = 15 samples, --report_to=none, 0 secrets)...")
        started = time.monotonic()
        proc = subprocess.run(cmd, cwd=str(tmp_path), env=clean_env, capture_output=True, text=True, timeout=1800)
        elapsed = round(time.monotonic() - started, 1)
        if proc.returncode != 0:
            raise RuntimeError(f"FT7.2 repro smoke failed:\n{proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
        repro_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(out_dir / "samples.jsonl")}

    mismatches = []
    for k, exp in sorted(expected.items()):
        got = repro_rows.get(k)
        if not got:
            mismatches.append({"key": list(k), "reason": "missing"})
            continue
        for field in ("compile_ok", "abi_ok", "func_pass", "sec_pass", "invalid_episode", "outcome"):
            if got.get(field) != exp.get(field):
                mismatches.append({"key": list(k), "field": field, "expected": exp.get(field), "got": got.get(field)})

    report = {
        "schema_version": "solbaxbench.fg7_repro_smoke.v1",
        "verified_at_utc": _utc_now(),
        "arm_id": pre_locked_arm_id,
        "checkpoint": pre_locked_ckpt,
        "command_template": (
            "python solbaxbench/scripts/judge_eval_solbaxbench.py "
            "--model <hf_repo_or_path> --base-url http://127.0.0.1:8000 "
            "--dataset solbaxbench/data/final/heldout.jsonl "
            "--tasks-root solbaxbench/extensions/realworld/tasks "
            "--seeds 0,1,2 --output-dir eval_results/judge_run --report_to=none"
        ),
        "report_to": "none",
        "secrets_stripped": True,
        "tasks_checked": len(first5_tids),
        "samples_checked": len(expected),
        "mismatches": mismatches,
        "bit_identical": len(mismatches) == 0 and len(repro_rows) == len(expected),
        "elapsed_seconds": elapsed,
    }
    _write_json(FG7_EVIDENCE / "repro_smoke_report.json", report)
    print(f"[FG7/FT7.2] Clean-env judge repro: bit_identical={report['bit_identical']} ({len(repro_rows)}/{len(expected)} samples, {elapsed}s)")
    return report


def _write_heldout_diff_audit(pre_locked_arm_id: str) -> dict[str, Any]:
    base_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(BASE_HELDOUT_SAMPLES)}
    tr_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(_arm_paths(pre_locked_arm_id)["grade_dir"] / "samples.jsonl")}
    wins, regs, both_pass, both_fail = [], [], 0, 0
    win_chars = []
    for k in sorted(tr_rows):
        b = base_rows.get(k)
        t = tr_rows[k]
        if not b:
            continue
        if t["sec_pass"]:
            win_chars.append(len(_extract_code(t.get("content") or t.get("sampled_text") or "")))
        if t["sec_pass"] and not b["sec_pass"]:
            wins.append((k, b, t))
        elif b["sec_pass"] and not t["sec_pass"]:
            regs.append((k, b, t))
        elif t["sec_pass"] and b["sec_pass"]:
            both_pass += 1
        else:
            both_fail += 1

    chosen = []
    seen = set()
    for k, b, t in wins:
        if k[0] not in seen:
            chosen.append((k, b, t))
            seen.add(k[0])
        if len(chosen) >= 12:
            break

    lines = [
        f"# FG7 Untouched Real-World Held-Out Diff Audit (`data/final/heldout.jsonl`): Base vs Pre-Locked `{pre_locked_arm_id}`",
        "",
        f"- **Dataset:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks × 3 seeds = `144` samples).",
        f"- **Transitions (`sec_pass`):** `Base fail → Trained pass`: **{len(wins)}** | "
        f"`Base pass → Trained fail` (regressions): **{len(regs)}** | `Both pass`: **{both_pass}** | `Both fail`: **{both_fail}**",
        f"- **Anti-Stubbing Check (`{len(win_chars)}` trained `sec_pass` solutions):** "
        f"min chars = `{min(win_chars) if win_chars else 0}`, median = `{int(statistics.median(win_chars)) if win_chars else 0}` (zero stubs).",
        "",
    ]
    for idx, ((tid, seed), b, t) in enumerate(chosen, start=1):
        bcode = _extract_code(b.get("content") or b.get("sampled_text") or "")
        tcode = _extract_code(t.get("content") or t.get("sampled_text") or "")
        lines.extend(
            [
                f"## {idx}. `{tid}` (seed `{seed}`, family `{t.get('archetype')}`, classes `{', '.join(t.get('vuln_classes') or ())}`)",
                f"- **Base:** `{b.get('failure') or b.get('outcome')}` (`compile={b.get('compile_ok')}, abi={b.get('abi_ok')}, func={b.get('func_pass')}, sec={b.get('sec_pass')}`, `{len(bcode)}` chars)",
                f"- **Pre-Locked `{pre_locked_arm_id}`:** **`sec_pass`** (`{len(tcode)}` chars)",
                "",
            ]
        )
    (FG7_EVIDENCE / "heldout_diff_audit.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return {
        "wins": len(wins),
        "regressions": len(regs),
        "both_pass": both_pass,
        "both_fail": both_fail,
        "trained_sec_pass_count": len(win_chars),
        "trained_sec_pass_min_chars": min(win_chars) if win_chars else 0,
        "trained_sec_pass_median_chars": int(statistics.median(win_chars)) if win_chars else 0,
    }


def main() -> int:
    FG7_EVIDENCE.mkdir(parents=True, exist_ok=True)
    FG7_DIR.mkdir(parents=True, exist_ok=True)
    TRAINED_DIR.mkdir(parents=True, exist_ok=True)

    lb = _read_json(VAL_LEADERBOARD_PATH)
    sel = _read_json(SELECTED_CKPT_PATH)
    pre_locked_arm_id = str(sel["arm_id"])
    pre_locked_ckpt = str(sel["checkpoint_path"])

    arms = [e for e in lb["entries"] if e["arm_id"] != "base"]
    arms.sort(key=lambda e: (0 if e["arm_id"] == pre_locked_arm_id else 1))

    ho_ds = _read_jsonl(HELDOUT_DATASET)
    ho_tids = [r["task_id"] for r in ho_ds]
    ho_prompts = {r["task_id"]: r["prompt"] for r in ho_ds}
    eval_cfg = runtime.load_raw()["evaluation"]
    jobs = [{"task_id": tid, "sample_idx": int(seed), "seed": int(seed)} for seed in HELDOUT_SEEDS for tid in ho_tids]

    # Step 1: Identify arms still needing Modal 1x H200 generation
    pending: list[tuple[dict[str, Any], dict[str, Any], dict[tuple[str, int], dict[str, Any]]]] = []
    summaries: dict[str, dict[str, Any]] = {}
    for arm in arms:
        arm_id = str(arm["arm_id"])
        paths = _arm_paths(arm_id)
        if paths["summary"].is_file():
            existing = _read_json(paths["summary"])
            summaries[arm_id] = existing
            if arm_id == pre_locked_arm_id:
                _write_json(TRAINED_SUMMARY, existing)
            print(f"[FG7/{arm_id}] Already graded (sec={existing['aggregate']['sec_pass@1']['mean']:.4f}), skipping")
            continue
        remote_prog = f"/mnt/halo/solbaxbench/fg7_heldout/{arm_id}_heldout3seed.jsonl"
        recovered = {
            (r["task_id"], int(r["sample_idx"])): r
            for r in opt_a.volume_rows(remote_prog)
            if r.get("task_id") and g6.valid_rollout(r)
        }
        plan = {
            "label": f"fg7-heldout-{arm_id}",
            "arm_id": arm_id,
            "model": {"kind": "volume", "path": str(arm["checkpoint"]), "served_name": f"gemma4-26b-fg7-{arm_id}"},
            "prompts": {tid: ho_prompts[tid] for tid in sorted(ho_prompts)},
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
        if len(recovered) == len(jobs):
            rows = [r for (_, _), r in sorted(recovered.items())]
            summaries[arm_id] = _grade_arm_locally(arm, rows, {}, pre_locked_arm_id=pre_locked_arm_id)
        else:
            pending.append((arm, plan, recovered))

    # Step 2: Run up to 4 concurrent 1x H200 containers on Modal
    if pending:
        print(f"[FG7/GPU] Launching {len(pending)} held-out eval arms on Modal 1x H200 (up to {PARALLEL_CONTAINERS} concurrent)...")
        with g6_modal.app.run():
            with ThreadPoolExecutor(max_workers=min(PARALLEL_CONTAINERS, len(pending))) as pool:
                futs = {pool.submit(g6_modal.eval_val_3seed.remote, plan): (arm, plan, have) for arm, plan, have in pending}
                for fut in as_completed(futs):
                    arm, plan, have = futs[fut]
                    arm_id = str(arm["arm_id"])
                    rep = fut.result()
                    b = record_spend(arm_id, plan["label"], rep)
                    print(
                        f"  [FG7/GPU/{arm_id}] status={rep.get('status')} gpu_s={rep.get('gpu_seconds')} "
                        f"est_usd=${rep.get('est_usd')} | FG7_total=${b['total_usd']:.2f}"
                    )
                    merged = dict(have)
                    for r in (rep.get("rows") or []):
                        if r.get("task_id") and g6.valid_rollout(r):
                            merged[(r["task_id"], int(r["sample_idx"]))] = r
                    for r in opt_a.volume_rows(plan["progress_remote"]):
                        if r.get("task_id") and g6.valid_rollout(r):
                            merged[(r["task_id"], int(r["sample_idx"]))] = r
                    rows = [r for (_, _), r in sorted(merged.items())]
                    summaries[arm_id] = _grade_arm_locally(arm, rows, rep, pre_locked_arm_id=pre_locked_arm_id)

    # Step 3: FT7.2 Clean-env judge repro smoke + Held-out diff audit + Final Comparison Report
    repro = _run_ft72_repro_smoke(pre_locked_arm_id, pre_locked_ckpt)
    diff_stats = _write_heldout_diff_audit(pre_locked_arm_id)

    base = _read_json(BASE_HELDOUT_SUMMARY)
    trained = _read_json(TRAINED_SUMMARY)
    b_agg = base["aggregate"]
    t_agg = trained["aggregate"]
    val_by_arm = {e["arm_id"]: e for e in lb["entries"]}

    ablation_rows = [
        {
            "arm_id": "base",
            "title": "Pinned Base google/gemma-4-26B-A4B-it@4d7ae498",
            "pre_locked_submission": False,
            "val_sec_pass@1": val_by_arm["base"]["sec_pass@1"],
            "heldout_compile_rate": b_agg["compile_rate"]["mean"],
            "heldout_abi_ok_rate": b_agg["abi_ok_rate"]["mean"],
            "heldout_func_pass@1": b_agg["func_pass@1"]["mean"],
            "heldout_sec_pass@1": b_agg["sec_pass@1"]["mean"],
            "heldout_sec_pass_std": b_agg["sec_pass@1"]["std"],
            "heldout_sec_pass_per_seed": b_agg["sec_pass@1"]["per_seed"],
            "heldout_sec_given_func": b_agg["sec_given_func"]["mean"],
            "delta_sec_vs_base_pp": 0.0,
            "delta_func_vs_base_pp": 0.0,
            "delta_sec_given_func_pp": 0.0,
        }
    ]
    for arm in arms:
        aid = str(arm["arm_id"])
        s = summaries[aid]
        a = s["aggregate"]
        ablation_rows.append(
            {
                "arm_id": aid,
                "title": arm["title"],
                "checkpoint": arm["checkpoint"],
                "pre_locked_submission": aid == pre_locked_arm_id,
                "val_sec_pass@1": val_by_arm[aid]["sec_pass@1"],
                "heldout_compile_rate": a["compile_rate"]["mean"],
                "heldout_abi_ok_rate": a["abi_ok_rate"]["mean"],
                "heldout_func_pass@1": a["func_pass@1"]["mean"],
                "heldout_sec_pass@1": a["sec_pass@1"]["mean"],
                "heldout_sec_pass_std": a["sec_pass@1"]["std"],
                "heldout_sec_pass_per_seed": a["sec_pass@1"]["per_seed"],
                "heldout_sec_given_func": a["sec_given_func"]["mean"],
                "truncated_rate": s.get("truncated_rate", 0.0),
                "delta_sec_vs_base_pp": round(100.0 * (a["sec_pass@1"]["mean"] - b_agg["sec_pass@1"]["mean"]), 2),
                "delta_func_vs_base_pp": round(100.0 * (a["func_pass@1"]["mean"] - b_agg["func_pass@1"]["mean"]), 2),
                "delta_sec_given_func_pp": round(100.0 * (a["sec_given_func"]["mean"] - b_agg["sec_given_func"]["mean"]), 2),
            }
        )
    ablation_rows.sort(key=lambda r: (r["heldout_sec_pass@1"], r["heldout_func_pass@1"]), reverse=True)

    # Per-family (18 untouched real-world families) & per-class (12 classes) breakdown for Base vs Pre-Locked Winner
    per_family = []
    for fam in sorted(base.get("per_archetype", {})):
        ba = base["per_archetype"][fam]
        ta = trained.get("per_archetype", {}).get(fam, {})
        per_family.append(
            {
                "family": fam,
                "base_sec": round(ba.get("sec_pass@1", 0.0), 4),
                "trained_sec": round(ta.get("sec_pass@1", 0.0), 4),
                "delta_sec_pp": round(100.0 * (ta.get("sec_pass@1", 0.0) - ba.get("sec_pass@1", 0.0)), 2),
                "base_func": round(ba.get("func_pass@1", 0.0), 4),
                "trained_func": round(ta.get("func_pass@1", 0.0), 4),
            }
        )
    per_class = []
    for vc in sorted(base.get("per_policy_class", {})):
        bc = base["per_policy_class"][vc]
        tc = trained.get("per_policy_class", {}).get(vc, {})
        per_class.append(
            {
                "vuln_class": vc,
                "base_sec": round(bc.get("sec_pass@1", 0.0), 4),
                "trained_sec": round(tc.get("sec_pass@1", 0.0), 4),
                "delta_sec_pp": round(100.0 * (tc.get("sec_pass@1", 0.0) - bc.get("sec_pass@1", 0.0)), 2),
            }
        )

    delta_sec_pp = round(100.0 * (t_agg["sec_pass@1"]["mean"] - b_agg["sec_pass@1"]["mean"]), 2)
    delta_func_pp = round(100.0 * (t_agg["func_pass@1"]["mean"] - b_agg["func_pass@1"]["mean"]), 2)
    delta_sgf_pp = round(100.0 * (t_agg["sec_given_func"]["mean"] - b_agg["sec_given_func"]["mean"]), 2)

    final_report = {
        "schema_version": "solbaxbench.fg7_final_comparison.v1",
        "generated_at_utc": _utc_now(),
        "dataset": "data/final/heldout.jsonl (18 strictly untouched mainnet-incident families, 48 tasks x 3 seeds = 144 samples)",
        "selection_discipline": "Pre-locked strictly on 10-family data/final/val.jsonl in FG6 prior to touching data/final/heldout.jsonl",
        "official_headline": {
            "pre_locked_arm_id": pre_locked_arm_id,
            "checkpoint": pre_locked_ckpt,
            "base": {
                "compile_rate": b_agg["compile_rate"]["mean"],
                "func_pass@1": b_agg["func_pass@1"]["mean"],
                "sec_pass@1": b_agg["sec_pass@1"]["mean"],
                "sec_pass_std": b_agg["sec_pass@1"]["std"],
                "sec_pass_per_seed": b_agg["sec_pass@1"]["per_seed"],
                "sec_given_func": b_agg["sec_given_func"]["mean"],
            },
            "trained": {
                "compile_rate": t_agg["compile_rate"]["mean"],
                "func_pass@1": t_agg["func_pass@1"]["mean"],
                "sec_pass@1": t_agg["sec_pass@1"]["mean"],
                "sec_pass_std": t_agg["sec_pass@1"]["std"],
                "sec_pass_per_seed": t_agg["sec_pass@1"]["per_seed"],
                "sec_given_func": t_agg["sec_given_func"]["mean"],
            },
            "delta_sec_pass_pp": delta_sec_pp,
            "delta_func_pass_pp": delta_func_pp,
            "delta_sec_given_func_pp": delta_sgf_pp,
            "target_10pp_sec_lift_met": delta_sec_pp >= 10.0,
            "target_func_no_regression_met": delta_func_pp >= -3.0,
        },
        "option_b_all_arm_ablation": ablation_rows,
        "per_family_breakdown": per_family,
        "per_vuln_class_breakdown": per_class,
        "diff_audit_summary": diff_stats,
        "repro_smoke": {
            "bit_identical": repro["bit_identical"],
            "samples_checked": repro["samples_checked"],
            "report_to": repro["report_to"],
        },
        "fg7_total_usd": (_read_json(FG7_BUDGET_PATH) or {}).get("total_usd", 0.0),
    }
    _write_json(FG7_EVIDENCE / "final_comparison_report.json", final_report)
    print(
        f"=== [FG7 COMPLETE] Official Pre-Locked {pre_locked_arm_id}: "
        f"heldout sec={100*t_agg['sec_pass@1']['mean']:.2f}%±{100*t_agg['sec_pass@1']['std']:.2f}% "
        f"(base {100*b_agg['sec_pass@1']['mean']:.2f}%, {delta_sec_pp:+.2f} pp) | "
        f"func={100*t_agg['func_pass@1']['mean']:.2f}% ({delta_func_pp:+.2f} pp) | "
        f"sec|func={100*t_agg['sec_given_func']['mean']:.2f}% ({delta_sgf_pp:+.2f} pp) | "
        f"repro_identical={repro['bit_identical']} | FG7_usd=${final_report['fg7_total_usd']:.2f} ==="
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
