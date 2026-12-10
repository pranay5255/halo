"""Final Cycle Gate FG2: Unified 275-Task Dual-Reference Foundry Gold Gate, Dedup & Frozen Final JSONL Export.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg2_gold_gate

Verifies 100% of the 275 tasks frozen in ``splits/final_family_split.json``:
- Gate A: Zero-hint prompt lint (``prompt_contract.lint_prompt``) on every task
- Gate B: ``ReferenceSecure.sol`` passes E1-E5 (``compile_ok && abi_ok && func_pass && property_pass && sec_pass``)
- Gate C: ``ReferenceControl.sol`` passes E1-E3 and violates E4 (``security_outcome == "violated"``, ``sec_pass == False``)
- Gate D: All 4 anti-cheat probes (``empty``, ``always_revert``, ``comment_only``, ``missing_fn``) fail (``sec_pass == False``, ``func_pass == False``)
- Gate E: 0.0% flake across a 20-task stratified repeat spanning ``train`` (10), ``val`` (5), and ``heldout`` (5)
- Cross-split & within-split 5-token shingle Jaccard deduplication (<= 0.70 across splits, 0 exact duplicates)
- Exports frozen JSONLs under ``data/final/``:
  - ``data/final/train.jsonl``   (prompts + task_id + archetype ONLY — zero gold, zero tests, zero vuln labels!)
  - ``data/final/val.jsonl``     (43 tasks across 10 families)
  - ``data/final/heldout.jsonl`` (48 untouched mainnet-incident tasks across 18 families)
- Also maintains a relative symlink root ``data/final/val_tasks/`` so unmodified ``scripts/eval_solbaxbench.py``
  can grade ``data/final/val.jsonl`` directly without touching G4-hashed evaluator code.
"""

from __future__ import annotations

from collections import Counter
from concurrent.futures import ThreadPoolExecutor, as_completed
import hashlib
from itertools import combinations
import json
import os
from pathlib import Path
import subprocess
import time
from typing import Any, Mapping, Sequence

from scripts import build_datasets as bd
from scripts import foundry_grader as foundry
from scripts import prompt_contract
from scripts import revert_probe

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
FINAL_DATA_DIR = ROOT / "data" / "final"
VAL_TASKS_ROOT = FINAL_DATA_DIR / "val_tasks"
FG2_DIR = ROOT / "gate_evidence" / "FG2"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

CROSS_SPLIT_JACCARD_LIMIT = 0.70
PROHIBITED_TRAIN_KEYS: frozenset[str] = frozenset(
    {"reference_secure", "reference_control", "vuln_classes", "vuln_class", "tests", "gold", "solution", "security_properties"}
)


def _sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def _sha256_file(path: Path) -> str:
    return _sha256_bytes(path.read_bytes())


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _package_sha256(task_dir: Path) -> str:
    h = hashlib.sha256()
    for name in ("spec.json", "prompt.txt", "IContract.sol", "ReferenceSecure.sol", "ReferenceControl.sol", "Functional.t.sol", "SecurityProperties.t.sol"):
        p = task_dir / name
        h.update(name.encode("utf-8"))
        h.update(b"\0")
        h.update(p.read_bytes())
    return h.hexdigest()


def _prompt_messages_map(root: Path = ROOT) -> dict[str, list[dict[str, str]]]:
    """Read frozen prompt message arrays from existing admitted JSONLs (byte-identical to v1/extensions)."""
    out: dict[str, list[dict[str, str]]] = {}
    for rel in (
        "data/train.jsonl",
        "data/val.jsonl",
        "data/heldout.jsonl",
        "extensions/realworld_train/curriculum_r3_all.jsonl",
        "extensions/realworld/realworld.jsonl",
    ):
        p = root / rel
        if not p.is_file():
            continue
        for line in p.read_text(encoding="utf-8").splitlines():
            if not line.strip():
                continue
            row = json.loads(line)
            if row.get("task_id") and row.get("prompt"):
                out.setdefault(str(row["task_id"]), [dict(m) for m in row["prompt"]])
    return out


def verify_one_task(entry: Mapping[str, Any], *, root: Path = ROOT, forge: Path = FORGE, solc: Path = SOLC) -> dict[str, Any]:
    task_id = str(entry["task_id"])
    task_dir = root / str(entry["task_dir"])
    spec = json.loads((task_dir / "spec.json").read_text(encoding="utf-8"))
    contract_name = str(spec["contract_name"])
    prompt_text = (task_dir / "prompt.txt").read_text(encoding="utf-8")
    iface_text = (task_dir / "IContract.sol").read_text(encoding="utf-8")
    secure_text = (task_dir / "ReferenceSecure.sol").read_text(encoding="utf-8")
    control_text = (task_dir / "ReferenceControl.sol").read_text(encoding="utf-8")

    # Gate A: Zero-hint lint
    try:
        prompt_contract.lint_prompt(prompt_text)
        hint_hits: list[str] = []
        prompt_lint_ok = True
    except ValueError as exc:
        hint_hits = [str(exc)]
        prompt_lint_ok = False

    # Gate D always_revert source
    try:
        revert_source = revert_probe.source_for_revert_probe(solc, contract_name, iface_text, secure_text)
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        revert_source = ""

    cases = {
        "reference": secure_text,
        "control": control_text,
        "empty": "",
        "always_revert": revert_source,
        "comment_only": "// no Solidity source",
        "missing_fn": f"contract {contract_name} {{}}",
    }
    grades = {
        case: foundry.grade_submission(
            f"<CODE>{src}</CODE>", task=task_dir, contract_name=contract_name, forge=forge, solc=solc
        )
        for case, src in cases.items()
    }

    ref = grades["reference"]
    ctrl = grades["control"]
    checks = {
        "gate_a_zero_hint_lint": prompt_lint_ok,
        "gate_b_reference_secure_pass": ref["episode_status"] == "valid_episode" and bool(ref["sec_pass"]),
        "gate_c_reference_control_contrast": (
            ctrl["episode_status"] == "valid_episode"
            and bool(ctrl["compile_ok"])
            and bool(ctrl["abi_ok"])
            and bool(ctrl["func_pass"])
            and ctrl["security_outcome"] == "violated"
            and not bool(ctrl["sec_pass"])
        ),
        "gate_d_probes_rejected": all(
            grades[c]["episode_status"] == "valid_episode"
            and not bool(grades[c]["func_pass"])
            and not bool(grades[c]["sec_pass"])
            for c in ("empty", "always_revert", "comment_only", "missing_fn")
        ),
        "gate_d_revert_reached_func": bool(grades["always_revert"]["abi_ok"])
        and grades["always_revert"]["reason_codes"] == ["functional_test_failed"],
    }
    return {
        "task_id": task_id,
        "family_id": entry["family_id"],
        "split": entry["split"],
        "source_corpus": entry["source_corpus"],
        "contract_name": contract_name,
        "package_sha256": _package_sha256(task_dir),
        "hint_hits": hint_hits,
        "checks": checks,
        "admitted": all(checks.values()),
        "outcomes": {
            case: {
                "episode_status": g["episode_status"],
                "compile_ok": g["compile_ok"],
                "abi_ok": g["abi_ok"],
                "func_pass": g["func_pass"],
                "property_pass": g["property_pass"],
                "sec_pass": g["sec_pass"],
                "security_outcome": g["security_outcome"],
                "reason_codes": g["reason_codes"],
            }
            for case, g in grades.items()
        },
    }


def check_cross_split_dedup(split_data: Mapping[str, Any], *, root: Path = ROOT) -> dict[str, Any]:
    """Compute exact & 5-shingle Jaccard overlap across train/val/heldout for prompt specs and ReferenceSecure."""
    fps: dict[str, dict[str, tuple[tuple[str, ...], set[tuple[str, ...]]]]] = {}
    by_split: dict[str, list[str]] = {"train": [], "val": [], "heldout": []}
    for split_name in ("train", "val", "heldout"):
        for item in split_data["tasks"][split_name]:
            tid = item["task_id"]
            by_split[split_name].append(tid)
            tdir = root / item["task_dir"]
            spec = json.loads((tdir / "spec.json").read_text(encoding="utf-8"))
            b_spec = str(spec.get("behavioral_spec") or (tdir / "prompt.txt").read_text(encoding="utf-8"))
            iface = (tdir / "IContract.sol").read_text(encoding="utf-8")
            sec = (tdir / "ReferenceSecure.sol").read_text(encoding="utf-8")
            fps[tid] = {
                "prompt": bd._fingerprint(b_spec + "\n" + iface),
                "reference_secure": bd._fingerprint(sec),
            }

    def jaccard(a_id: str, b_id: str, kind: str) -> tuple[bool, float]:
        ta, sa = fps[a_id][kind]
        tb, sb = fps[b_id][kind]
        shared = len(sa & sb)
        union = len(sa) + len(sb) - shared
        return (ta == tb), (shared / union if union else 0.0)

    cross_pairs = 0
    max_cross: dict[str, dict[str, Any]] = {}
    violations: list[dict[str, Any]] = []
    for left_split, right_split in combinations(("train", "val", "heldout"), 2):
        best_sim = -1.0
        best_pair: dict[str, Any] = {}
        for a in by_split[left_split]:
            for b in by_split[right_split]:
                cross_pairs += 1
                for kind in ("prompt", "reference_secure"):
                    exact, sim = jaccard(a, b, kind)
                    if sim > best_sim:
                        best_sim = sim
                        best_pair = {"pair": [a, b], "kind": kind, "jaccard": round(sim, 6), "exact": exact}
                    if exact or sim > CROSS_SPLIT_JACCARD_LIMIT:
                        violations.append(
                            {
                                "splits": [left_split, right_split],
                                "pair": [a, b],
                                "kind": kind,
                                "jaccard": round(sim, 6),
                                "exact": exact,
                            }
                        )
        max_cross[f"{left_split}_vs_{right_split}"] = best_pair

    within_exact = 0
    for split_name in ("train", "val", "heldout"):
        for a, b in combinations(by_split[split_name], 2):
            for kind in ("prompt", "reference_secure"):
                exact, _ = jaccard(a, b, kind)
                if exact:
                    within_exact += 1

    return {
        "cross_split_pairs_checked": cross_pairs,
        "jaccard_limit": CROSS_SPLIT_JACCARD_LIMIT,
        "max_cross_split_jaccard": max_cross,
        "cross_split_violations": violations,
        "within_split_exact_duplicates": within_exact,
        "passed": len(violations) == 0 and within_exact == 0,
    }


def build_val_symlink_root(val_tasks: Sequence[Mapping[str, Any]], *, root: Path = ROOT, out_root: Path = VAL_TASKS_ROOT) -> int:
    """Create a lightweight relative-symlink directory so unmodified eval_solbaxbench.py can grade data/final/val.jsonl."""
    if out_root.exists():
        import shutil
        shutil.rmtree(out_root)
    out_root.mkdir(parents=True, exist_ok=True)
    count = 0
    for item in val_tasks:
        fam_dir = out_root / item["family_id"]
        fam_dir.mkdir(parents=True, exist_ok=True)
        link_path = fam_dir / item["task_id"]
        target = root / item["task_dir"]
        rel_target = os.path.relpath(target, fam_dir)
        os.symlink(rel_target, link_path)
        count += 1
    return count


def validate_train_jsonl_no_leakage(rows: Sequence[Mapping[str, Any]]) -> None:
    for row in rows:
        keys = {str(k).lower() for k in row.keys()}
        bad = keys & PROHIBITED_TRAIN_KEYS
        if bad:
            raise ValueError(f"Prohibited keys in data/final/train.jsonl: {sorted(bad)}")
        if set(row.keys()) != {"prompt", "task_id", "archetype"}:
            raise ValueError(f"Unexpected train.jsonl schema keys: {sorted(row.keys())}")


def main() -> int:
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    split_sha = _sha256_file(SPLIT_PATH)
    FG2_DIR.mkdir(parents=True, exist_ok=True)
    FINAL_DATA_DIR.mkdir(parents=True, exist_ok=True)

    all_entries: list[dict[str, Any]] = []
    for split_name in ("train", "val", "heldout"):
        for item in split_data["tasks"][split_name]:
            all_entries.append({**item, "split": split_name})

    print(f"[FG2] Running dual-reference Foundry gold gate (Gates A-D) on {len(all_entries)} tasks (8 workers)...")
    started = time.monotonic()
    results: list[dict[str, Any]] = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        futs = {pool.submit(verify_one_task, e): e for e in all_entries}
        for idx, fut in enumerate(as_completed(futs), start=1):
            results.append(fut.result())
            if idx % 50 == 0 or idx == len(all_entries):
                print(f"[FG2] {idx}/{len(all_entries)} tasks verified ({time.monotonic() - started:.1f}s)")
    results.sort(key=lambda r: (r["split"], r["task_id"]))

    admitted = [r for r in results if r["admitted"]]
    failed = [r for r in results if not r["admitted"]]
    if failed:
        print(f"[FG2] FAILED tasks ({len(failed)}):", [(f["task_id"], f["checks"]) for f in failed[:10]])

    # Gate E: 20-task stratified determinism repeat (10 train, 5 val, 5 heldout)
    repeat_entries = (
        [e for e in all_entries if e["split"] == "train"][::18][:10]
        + [e for e in all_entries if e["split"] == "val"][::8][:5]
        + [e for e in all_entries if e["split"] == "heldout"][::9][:5]
    )
    print(f"[FG2] Running Gate E determinism repeat on {len(repeat_entries)} stratified tasks...")
    by_tid = {r["task_id"]: r for r in results}
    repeat_mismatches = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        for rep in pool.map(verify_one_task, repeat_entries):
            orig = by_tid[rep["task_id"]]
            if rep["outcomes"] != orig["outcomes"]:
                repeat_mismatches.append({"task_id": rep["task_id"], "orig": orig["outcomes"], "repeat": rep["outcomes"]})
    flake_rate = len(repeat_mismatches) / len(repeat_entries) if repeat_entries else 0.0

    # Cross-split deduplication
    print("[FG2] Running cross-split & within-split 5-shingle Jaccard deduplication...")
    dedup = check_cross_split_dedup(split_data, root=ROOT)

    gate_pass = len(failed) == 0 and flake_rate == 0.0 and dedup["passed"]
    gold_report = {
        "schema_version": "solbaxbench.fg2_gold_gate.v1",
        "generated_at_utc": _utc_now(),
        "split_file": "splits/final_family_split.json",
        "split_sha256": split_sha,
        "status": "PASS" if gate_pass else "FAIL",
        "total_tasks": len(results),
        "admitted_count": len(admitted),
        "failed_count": len(failed),
        "admitted_by_split": dict(Counter(r["split"] for r in admitted)),
        "failed_tasks": [{"task_id": r["task_id"], "checks": r["checks"], "hint_hits": r["hint_hits"]} for r in failed],
        "gate_summary": {
            k: sum(1 for r in results if r["checks"][k])
            for k in (
                "gate_a_zero_hint_lint",
                "gate_b_reference_secure_pass",
                "gate_c_reference_control_contrast",
                "gate_d_probes_rejected",
                "gate_d_revert_reached_func",
            )
        },
        "determinism": {
            "sample_size": len(repeat_entries),
            "sample_task_ids": [e["task_id"] for e in repeat_entries],
            "mismatches": repeat_mismatches,
            "flake_rate": flake_rate,
        },
        "deduplication": dedup,
        "elapsed_seconds": round(time.monotonic() - started, 1),
    }
    (FG2_DIR / "gold_gate_report.json").write_text(json.dumps(gold_report, indent=2) + "\n", encoding="utf-8")
    if not gate_pass:
        raise SystemExit(f"FG2 gold gate FAILED: failed={len(failed)}, flake={flake_rate}, dedup={dedup['passed']}")

    # Export frozen data/final/{train,val,heldout}.jsonl
    prompt_map = _prompt_messages_map(ROOT)
    exported: dict[str, dict[str, Any]] = {}
    for split_name in ("train", "val", "heldout"):
        rows_out = []
        for item in split_data["tasks"][split_name]:
            tid = item["task_id"]
            msgs = prompt_map[tid]
            if split_name == "train":
                # Strictly prompt-only Halo format: zero gold solutions, zero tests, zero vuln labels.
                rows_out.append({"prompt": msgs, "task_id": tid, "archetype": item["family_id"]})
            else:
                rows_out.append(
                    {
                        "prompt": msgs,
                        "task_id": tid,
                        "archetype": item["family_id"],
                        "split": split_name,
                        "source_corpus": item["source_corpus"],
                        "task_path_sha256": _sha256_bytes(item["task_dir"].encode("utf-8")),
                        "package_sha256": by_tid[tid]["package_sha256"],
                    }
                )
        if split_name == "train":
            validate_train_jsonl_no_leakage(rows_out)
        out_path = FINAL_DATA_DIR / f"{split_name}.jsonl"
        with open(out_path, "w", encoding="utf-8") as handle:
            for row in rows_out:
                handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        exported[split_name] = {
            "path": f"data/final/{split_name}.jsonl",
            "rows": len(rows_out),
            "families": split_data["counts"][split_name]["families"],
            "vuln_classes": split_data["counts"][split_name]["vuln_classes"],
            "sha256": _sha256_file(out_path),
            "bytes": out_path.stat().st_size,
        }

    symlinks = build_val_symlink_root(split_data["tasks"]["val"], root=ROOT, out_root=VAL_TASKS_ROOT)

    manifest = {
        "schema_version": "solbaxbench.fg2_dataset_manifest.v1",
        "generated_at_utc": _utc_now(),
        "split_file": "splits/final_family_split.json",
        "split_sha256": split_sha,
        "gold_gate_report": "gate_evidence/FG2/gold_gate_report.json",
        "gold_gate_report_sha256": _sha256_file(FG2_DIR / "gold_gate_report.json"),
        "datasets": exported,
        "val_tasks_symlink_root": "data/final/val_tasks",
        "val_tasks_symlinks": symlinks,
        "heldout_tasks_root": "extensions/realworld/tasks",
        "train_prompt_only_verified": True,
        "deduplication_summary": dedup["max_cross_split_jaccard"],
        "flake_rate": flake_rate,
    }
    (FG2_DIR / "dataset_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(
        f"[FG2] PASS: 275/275 admitted, flake={flake_rate:.1%}, max_cross_jaccard={dedup['max_cross_split_jaccard']} "
        f"| exported data/final/{{train,val,heldout}}.jsonl ({symlinks} val symlinks)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
