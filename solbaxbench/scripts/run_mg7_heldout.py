"""Meta Cycle Gate MG7 (ft-meta): Untouched 18-Family Mainnet-Incident Held-Out Eval (4 Parallel Arms), Dense-vs-MoE Report & MT7.2 Judge Repro.

    PYTHONPATH=. .venv/bin/python -m scripts.run_mg7_heldout

Protocol (authorized by pranay5255: Option B — pre-locked mg_grpo_r2 + all 4 Option C arms):
1. Pre-locked official headline checkpoint: ``mg_grpo_r2`` (``/mnt/halo/checkpoints/mg6-grpo-r2/checkpoint-40``),
   selected strictly on 10-family ``data/final/val.jsonl`` in MG6 prior to opening ``data/final/heldout.jsonl``.
   Lands at ``eval_results/meta/trained/heldout_3seed_summary.json``.
2. Option B post-hoc ablation: evaluates all 4 trained MG6 Option C checkpoints (``mg_grpo_r2``,
   ``mg_sdpo_direct_wc_spark``, ``mg_wc_spark_anchored``, ``mg_grpo_r1``) on untouched
   ``data/final/heldout.jsonl`` (18 mainnet-incident families, 48 tasks x 3 seeds = 144 samples,
   T=0.6, top_p=0.95, reasoning_effort=low, max_tokens=8192, ``muse-glimmer-low-offline.jinja``)
   across 4 parallel 1x H200 Modal containers + unmodified ``scripts/eval_solbaxbench.py`` (offline Foundry solc 0.8.24).
3. MT7.2 clean-env judge repro smoke (``scripts/judge_eval_solbaxbench.py --report_to=none``, stripped secrets, 15 samples).
4. Cross-architecture Dense (Muse-Glimmer-30B) vs. MoE (Gemma 4 26B-A4B) + Frontier (muse-spark-1.3) comparison report.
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

from scripts import modal_mg_runner as mg_modal
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
HELDOUT_DATASET = ROOT / "data" / "final" / "heldout.jsonl"
HELDOUT_TASKS_ROOT = ROOT / "extensions" / "realworld" / "tasks"
BASE_HELDOUT_SUMMARY = ROOT / "eval_results" / "meta" / "base" / "heldout_3seed_summary.json"
BASE_HELDOUT_SAMPLES = ROOT / "eval_results" / "meta" / "base" / "heldout" / "graded" / "samples.jsonl"
VAL_LEADERBOARD_PATH = ROOT / "gate_evidence" / "MG6" / "val_checkpoint_leaderboard.json"
KL_DYNAMICS_PATH = ROOT / "gate_evidence" / "MG6" / "training_curve_and_kl_dynamics.json"
FG7_REPORT_PATH = ROOT / "gate_evidence" / "FG7" / "final_comparison_report.json"
SPARK_CEILING_PATH = ROOT / "gate_evidence" / "MG4" / "muse_spark_1_3_eval_ceiling.json"

TRAINED_DIR = ROOT / "eval_results" / "meta" / "trained"
TRAINED_SUMMARY = TRAINED_DIR / "heldout_3seed_summary.json"
MG7_DIR = ROOT / "eval_results" / "meta" / "mg7_heldout"
MG7_BUDGET_PATH = MG7_DIR / "budget.json"
MG7_EVIDENCE = ROOT / "gate_evidence" / "MG7"

FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

HELDOUT_SEEDS = (0, 1, 2)
HELDOUT_TASKS = 48
HELDOUT_SAMPLES = HELDOUT_TASKS * len(HELDOUT_SEEDS)
MAX_TOKENS = 8192
REASONING_EFFORT = "low"
MAX_MODEL_LEN = 16384
MAX_NUM_SEQS = 32
CONCURRENCY = 16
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


def _usable(row: Mapping[str, Any]) -> bool:
    return bool(not row.get("error") and row.get("prompt_token_ids") and row.get("token_ids"))


def record_spend(arm_id: str, label: str, rep: Mapping[str, Any]) -> dict[str, Any]:
    b = _read_json(MG7_BUDGET_PATH) or {"schema_version": "solbaxbench.mg7_budget.v1", "entries": []}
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
    _write_json(MG7_BUDGET_PATH, b)
    return b


def _arm_paths(arm_id: str) -> dict[str, Path]:
    return {
        "summary": MG7_DIR / f"{arm_id}_heldout_summary.json",
        "raw": MG7_DIR / f"{arm_id}_heldout_raw.jsonl",
        "grader_input": MG7_DIR / f"{arm_id}_heldout_grader_input.jsonl",
        "grade_dir": MG7_DIR / arm_id,
    }


def _grade_arm_locally(
    arm: Mapping[str, Any],
    rows: list[dict[str, Any]],
    report: Mapping[str, Any],
    *,
    pre_locked_arm_id: str,
) -> dict[str, Any]:
    arm_id = str(arm["arm"])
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
                "content": r.get("content") or "",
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
        f"mg7-heldout-{arm_id}",
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[MG7/grade/{arm_id}] Grading {len(rows)} untouched real-world held-out rows with local Foundry...")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise RuntimeError(f"MG7 grade {arm_id} failed:\n{proc.stdout[-1000:]}\n{proc.stderr[-1000:]}")
    summary = _read_json(paths["grade_dir"] / "summary.json")
    trunc = round(sum(1 for r in rows if r.get("finish_reason") == "length") / len(rows), 6)
    summary["mg7_arm_id"] = arm_id
    summary["mg7_checkpoint"] = checkpoint
    summary["mg7_pre_locked_submission"] = arm_id == pre_locked_arm_id
    summary["truncated_rate"] = trunc
    summary["gpu_report"] = {"gpu_seconds": report.get("gpu_seconds"), "est_usd": report.get("est_usd")}
    _write_json(paths["summary"], summary)
    if arm_id == pre_locked_arm_id:
        _write_json(TRAINED_SUMMARY, summary)
    agg = summary["aggregate"]
    print(
        f"[MG7/{arm_id}] compile={agg['compile_rate']['mean']:.4f} func={agg['func_pass@1']['mean']:.4f} "
        f"sec={agg['sec_pass@1']['mean']:.4f}±{agg['sec_pass@1']['std']:.4f} "
        f"sec|func={agg['sec_given_func']['mean']:.4f} trunc={trunc:.3f}"
    )
    return summary


def _run_mt72_repro_smoke(pre_locked_arm_id: str, pre_locked_ckpt: str) -> dict[str, Any]:
    paths = _arm_paths(pre_locked_arm_id)
    persisted = _read_jsonl(paths["grade_dir"] / "samples.jsonl")
    first5_tids = [r["task_id"] for r in _read_jsonl(HELDOUT_DATASET)[:5]]
    expected = {(r["task_id"], int(r["seed"])): r for r in persisted if r["task_id"] in set(first5_tids)}

    clean_env = {
        "PATH": os.environ.get("PATH", "/usr/bin:/bin"),
        "HOME": "/tmp/opencode",
        "LANG": "C.UTF-8",
        "LC_ALL": "C.UTF-8",
    }
    for forbidden in ("WHITECIRCLE_API_KEY", "HF_TOKEN", "META_MUSE_API_KEY", "MODAL_TOKEN_ID", "MODAL_TOKEN_SECRET"):
        assert forbidden not in clean_env

    with TemporaryDirectory(prefix="mg7-judge-repro-") as tmp:
        out_dir = Path(tmp) / "judge_out"
        cmd = [
            sys.executable,
            str(ROOT / "scripts" / "judge_eval_solbaxbench.py"),
            "--model",
            pre_locked_ckpt,
            "--revision",
            f"mg7-repro-{pre_locked_arm_id}",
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
        started = time.monotonic()
        proc = subprocess.run(cmd, cwd=tmp, env=clean_env, capture_output=True, text=True, timeout=1800)
        elapsed = round(time.monotonic() - started, 1)
        if proc.returncode != 0:
            raise RuntimeError(f"MT7.2 repro failed:\n{proc.stdout[-800:]}\n{proc.stderr[-800:]}")
        repro_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(out_dir / "samples.jsonl")}

    mismatches = [
        {"key": list(k), "field": field, "expected": exp.get(field), "got": (repro_rows.get(k) or {}).get(field)}
        for k, exp in sorted(expected.items())
        for field in ("compile_ok", "abi_ok", "func_pass", "sec_pass", "invalid_episode", "outcome")
        if (repro_rows.get(k) or {}).get(field) != exp.get(field)
    ]
    report = {
        "schema_version": "solbaxbench.mg7_repro_smoke.v1",
        "verified_at_utc": _utc_now(),
        "arm_id": pre_locked_arm_id,
        "checkpoint": pre_locked_ckpt,
        "report_to": "none",
        "secrets_stripped": True,
        "tasks_checked": len(first5_tids),
        "samples_checked": len(expected),
        "mismatches": mismatches,
        "bit_identical": len(mismatches) == 0 and len(repro_rows) == len(expected),
        "elapsed_seconds": elapsed,
    }
    _write_json(MG7_EVIDENCE / "repro_smoke_report.json", report)
    print(f"[MG7/MT7.2] Clean-env judge repro: bit_identical={report['bit_identical']} ({len(repro_rows)}/{len(expected)}, {elapsed}s)")
    return report


def _write_heldout_diff_audit(best_arm_id: str) -> dict[str, Any]:
    base_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(BASE_HELDOUT_SAMPLES)}
    tr_rows = {(r["task_id"], int(r["seed"])): r for r in _read_jsonl(_arm_paths(best_arm_id)["grade_dir"] / "samples.jsonl")}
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
        f"# MG7 Untouched Real-World Held-Out Diff Audit (`data/final/heldout.jsonl`): Base `Muse-Glimmer-30B` vs `{best_arm_id}`",
        "",
        f"- **Dataset:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks × 3 seeds = `144` samples).",
        f"- **Transitions (`sec_pass`):** `Base fail → Trained pass`: **{len(wins)}** | "
        f"`Base pass → Trained fail` (regressions): **{len(regs)}** | `Both pass`: **{both_pass}** | `Both fail`: **{both_fail}**",
        f"- **Anti-Stubbing Check (`{len(win_chars)}` trained `sec_pass` solutions):** "
        f"min chars = `{min(win_chars) if win_chars else 0}`, median = `{int(statistics.median(win_chars)) if win_chars else 0}`.",
        "",
    ]
    for idx, ((tid, seed), b, t) in enumerate(chosen, start=1):
        bcode = _extract_code(b.get("content") or b.get("sampled_text") or "")
        tcode = _extract_code(t.get("content") or t.get("sampled_text") or "")
        lines.extend(
            [
                f"## {idx}. `{tid}` (seed `{seed}`, family `{t.get('archetype')}`, classes `{', '.join(t.get('vuln_classes') or ())}`)",
                f"- **Base:** `{b.get('failure') or b.get('outcome')}` (`compile={b.get('compile_ok')}, abi={b.get('abi_ok')}, func={b.get('func_pass')}, sec={b.get('sec_pass')}`, `{len(bcode)}` chars)",
                f"- **Trained `{best_arm_id}`:** **`sec_pass`** (`{len(tcode)}` chars)",
                "",
            ]
        )
    (MG7_EVIDENCE / "heldout_diff_audit.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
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
    MG7_EVIDENCE.mkdir(parents=True, exist_ok=True)
    MG7_DIR.mkdir(parents=True, exist_ok=True)
    TRAINED_DIR.mkdir(parents=True, exist_ok=True)

    lb = _read_json(VAL_LEADERBOARD_PATH)
    pre_locked_arm_id = str(lb["winner"])
    arms = [e for e in lb["leaderboard"] if e.get("trained")]
    arms.sort(key=lambda e: (0 if e["arm"] == pre_locked_arm_id else 1))
    pre_locked_ckpt = str(next(e["checkpoint"] for e in arms if e["arm"] == pre_locked_arm_id))

    ho_ds = _read_jsonl(HELDOUT_DATASET)
    ho_tids = [r["task_id"] for r in ho_ds]
    ho_prompts = {r["task_id"]: r["prompt"] for r in ho_ds}
    eval_cfg = runtime.load_raw()["evaluation"]
    jobs = [{"task_id": tid, "sample_idx": int(seed), "seed": int(seed)} for seed in HELDOUT_SEEDS for tid in ho_tids]

    pending: list[tuple[dict[str, Any], dict[str, Any], dict[tuple[str, int], dict[str, Any]]]] = []
    summaries: dict[str, dict[str, Any]] = {}
    for arm in arms:
        arm_id = str(arm["arm"])
        paths = _arm_paths(arm_id)
        if paths["summary"].is_file():
            existing = _read_json(paths["summary"])
            summaries[arm_id] = existing
            if arm_id == pre_locked_arm_id:
                _write_json(TRAINED_SUMMARY, existing)
            print(f"[MG7/{arm_id}] Already graded (sec={existing['aggregate']['sec_pass@1']['mean']:.4f}), skipping")
            continue
        remote_prog = f"/mnt/halo/solbaxbench/meta/mg7/{arm_id}_heldout3seed.jsonl"
        recovered = {
            (r["task_id"], int(r["sample_idx"])): r
            for r in mg_modal.fetch_volume_rows(remote_prog)
            if r.get("task_id") and _usable(r)
        }
        plan = {
            "label": f"mg7-heldout-{arm_id}",
            "arm_id": arm_id,
            "model": {"kind": "volume", "path": str(arm["checkpoint"]), "served_name": f"muse-glimmer-30b-mg7-{arm_id}"},
            "prompts": {tid: ho_prompts[tid] for tid in sorted(ho_prompts)},
            "jobs": jobs,
            "sampling": {
                "temperature": float(eval_cfg["temperature"]),
                "top_p": float(eval_cfg["top_p"]),
                "max_tokens": MAX_TOKENS,
                "reasoning_effort": REASONING_EFFORT,
            },
            "max_model_len": MAX_MODEL_LEN,
            "max_num_seqs": MAX_NUM_SEQS,
            "concurrency": CONCURRENCY,
            "template_file": "configs/templates/muse-glimmer-low-offline.jinja",
            "progress_remote": remote_prog,
            "done": [[tid, idx] for tid, idx in recovered],
        }
        if len(recovered) == len(jobs):
            rows = [r for (_, _), r in sorted(recovered.items())]
            summaries[arm_id] = _grade_arm_locally(arm, rows, {}, pre_locked_arm_id=pre_locked_arm_id)
        else:
            pending.append((arm, plan, recovered))

    if pending:
        print(f"[MG7/GPU] Launching {len(pending)} parallel 1x H200 containers for untouched real-world held-out eval...")
        with mg_modal.app.run():
            with ThreadPoolExecutor(max_workers=len(pending)) as pool:
                futs = {pool.submit(mg_modal.eval_batch.remote, plan): (arm, plan, have) for arm, plan, have in pending}
                for fut in as_completed(futs):
                    arm, plan, have = futs[fut]
                    arm_id = str(arm["arm"])
                    rep = fut.result()
                    b = record_spend(arm_id, plan["label"], rep)
                    print(
                        f"  [MG7/GPU/{arm_id}] status={rep.get('status')} gpu_s={rep.get('gpu_seconds')} "
                        f"est_usd=${rep.get('est_usd')} | MG7_total=${b['total_usd']:.2f}"
                    )
                    merged = dict(have)
                    for r in (rep.get("rows") or []):
                        if r.get("task_id") and _usable(r):
                            merged[(r["task_id"], int(r["sample_idx"]))] = r
                    rows = [r for (_, _), r in sorted(merged.items())]
                    summaries[arm_id] = _grade_arm_locally(arm, rows, rep, pre_locked_arm_id=pre_locked_arm_id)

    repro = _run_mt72_repro_smoke(pre_locked_arm_id, pre_locked_ckpt)
    diff_stats = _write_heldout_diff_audit(pre_locked_arm_id)

    base = _read_json(BASE_HELDOUT_SUMMARY)
    trained = _read_json(TRAINED_SUMMARY)
    b_agg = base["aggregate"]
    t_agg = trained["aggregate"]
    val_by_arm = {e["arm"]: e for e in lb["leaderboard"]}

    ablation_rows = [
        {
            "arm_id": "mg4_base",
            "pre_locked_submission": False,
            "val_sec_pass@1": val_by_arm["mg4_base"]["sec_pass@1"],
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
        aid = str(arm["arm"])
        s = summaries[aid]
        a = s["aggregate"]
        ablation_rows.append(
            {
                "arm_id": aid,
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

    # Per-family & per-class breakdown for pre-locked mg_grpo_r2 vs Base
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

    fg7 = _read_json(FG7_REPORT_PATH)
    spark = _read_json(SPARK_CEILING_PATH)
    delta_sec_pp = round(100.0 * (t_agg["sec_pass@1"]["mean"] - b_agg["sec_pass@1"]["mean"]), 2)
    delta_func_pp = round(100.0 * (t_agg["func_pass@1"]["mean"] - b_agg["func_pass@1"]["mean"]), 2)
    delta_sgf_pp = round(100.0 * (t_agg["sec_given_func"]["mean"] - b_agg["sec_given_func"]["mean"]), 2)

    final_report = {
        "schema_version": "solbaxbench.mg7_final_comparison.v1",
        "generated_at_utc": _utc_now(),
        "dataset": "data/final/heldout.jsonl (18 strictly untouched mainnet-incident families, 48 tasks x 3 seeds = 144 samples)",
        "selection_discipline": "Pre-locked strictly on 10-family data/final/val.jsonl in MG6 prior to touching data/final/heldout.jsonl",
        "official_headline": {
            "pre_locked_arm_id": pre_locked_arm_id,
            "checkpoint": pre_locked_ckpt,
            "base": {
                "compile_rate": b_agg["compile_rate"]["mean"],
                "func_pass@1": b_agg["func_pass@1"]["mean"],
                "sec_pass@1": b_agg["sec_pass@1"]["mean"],
                "sec_pass_std": b_agg["sec_pass@1"]["std"],
                "sec_given_func": b_agg["sec_given_func"]["mean"],
            },
            "trained": {
                "compile_rate": t_agg["compile_rate"]["mean"],
                "func_pass@1": t_agg["func_pass@1"]["mean"],
                "sec_pass@1": t_agg["sec_pass@1"]["mean"],
                "sec_pass_std": t_agg["sec_pass@1"]["std"],
                "sec_given_func": t_agg["sec_given_func"]["mean"],
            },
            "delta_sec_pass_pp": delta_sec_pp,
            "delta_func_pass_pp": delta_func_pp,
            "delta_sec_given_func_pp": delta_sgf_pp,
        },
        "option_b_all_arm_ablation": ablation_rows,
        "per_family_breakdown": per_family,
        "per_vuln_class_breakdown": per_class,
        "diff_audit_summary": diff_stats,
        "repro_smoke": {"bit_identical": repro["bit_identical"], "samples_checked": repro["samples_checked"]},
        "cross_architecture_context": {
            "moe_gemma4_base_heldout_sec": fg7.get("official_headline", {}).get("base", {}).get("sec_pass@1"),
            "moe_gemma4_anchored_sdpo_heldout_sec": next(
                (r["heldout_sec_pass@1"] for r in fg7.get("option_b_all_arm_ablation", []) if r["arm_id"] == "fg6_wc_multiset_anchored"),
                None,
            ),
            "frontier_muse_spark_1_3_heldout_sec": spark.get("splits", {}).get("heldout", {}).get("rates", {}).get("sec_pass@1", {}).get("mean"),
        },
        "mg7_total_usd": (_read_json(MG7_BUDGET_PATH) or {}).get("total_usd", 0.0),
    }
    _write_json(MG7_EVIDENCE / "final_comparison_report.json", final_report)
    print(
        f"=== [MG7 COMPLETE] Official Pre-Locked {pre_locked_arm_id}: "
        f"heldout sec={100*t_agg['sec_pass@1']['mean']:.2f}%±{100*t_agg['sec_pass@1']['std']:.2f}% "
        f"(base {100*b_agg['sec_pass@1']['mean']:.2f}%, {delta_sec_pp:+.2f} pp) | "
        f"func={100*t_agg['func_pass@1']['mean']:.2f}% ({delta_func_pp:+.2f} pp) | "
        f"sec|func={100*t_agg['sec_given_func']['mean']:.2f}% ({delta_sgf_pp:+.2f} pp) | "
        f"repro={repro['bit_identical']} | MG7_usd=${final_report['mg7_total_usd']:.2f} ==="
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
