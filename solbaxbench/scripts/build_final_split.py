"""Build and validate the Final Cycle (FG1) unified 61-family split across all 275 gold-gated tasks.

    PYTHONPATH=. .venv/bin/python -m scripts.build_final_split

Unifies:
- Frozen v1 admitted tasks (184 tasks, 26 families, ``tasks/``)
- Baseten real-world post-training extension (43 tasks, 17 families, ``extensions/realworld_train/tasks/``)
- Mistral real-world mainnet-incident extension (48 tasks, 18 families, ``extensions/realworld/tasks/``)

Into a strictly family-disjoint, leak-free final split (``splits/final_family_split.json``):
- ``train``   : 33 disjoint families (184 tasks), covering all 12/12 vulnerability classes
- ``val``     : 10 disjoint families (43 tasks -> 129 3-seed samples), covering 11/12 vulnerability classes
- ``heldout`` : all 18 strictly untouched mainnet-incident families (48 tasks -> 144 3-seed samples),
                covering all 12/12 vulnerability classes (zero prior model evaluations!)

Writes:
- ``splits/final_family_split.json``
- ``gate_evidence/FG1/split_freeze.json``
- ``gate_evidence/FG1/verifier_contract.json``
"""

from __future__ import annotations

from collections import Counter
import hashlib
import json
from pathlib import Path
import time
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
SPLIT_OUT = ROOT / "splits" / "final_family_split.json"
FG1_DIR = ROOT / "gate_evidence" / "FG1"

# 10 diverse validation families (4 v1 + 6 realworld_train = 43 tasks -> 129 3-seed samples, 11/12 vuln classes).
VAL_FAMILIES: frozenset[str] = frozenset(
    {
        # v1 (4 families, 27 tasks)
        "bonded-binary-market-vault",
        "cross-chain-message-relayer",
        "liquidatable-margin-manager",
        "orderbook-settlement-escrow",
        # realworld_train (6 families, 16 tasks)
        "trw-erc4626-fee-vault",
        "trw-proxy-admin-upgrade-gate",
        "trw-rate-limited-bridge-mint",
        "trw-lst-withdrawal-queue",
        "trw-flash-mint-settlement",
        "trw-concentrated-fee-ledger",
    }
)

EXPECTED_TOTAL_TASKS = 275
EXPECTED_TOTAL_FAMILIES = 61
ALL_12_VULN_CLASSES: frozenset[str] = frozenset(
    {
        "Solidity Reentrancy / CEI Violation",
        "Missing or Broken Access Control",
        "Unchecked External Call or ERC20 Return Value",
        "Precision Loss or Unfavorable Rounding",
        "Vault Share Inflation or First-Depositor Attack",
        "Signature Replay or Malleability",
        "Unprotected Initializer or Storage Collision",
        "Price Oracle Manipulation or Staleness",
        "DoS via Unbounded Loop or Push Payment",
        "Weak On-Chain Randomness or Timestamp Dependence",
        "Unsafe Integer Cast or Silent Overflow",
        "Fee-on-Transfer or Accounting Mismatch",
    }
)


def _sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _load_admitted_catalog(root: Path = ROOT) -> list[dict[str, Any]]:
    """Collect every admitted gold-gated task across v1, realworld_train, and realworld_eval."""
    v1_ids: dict[str, str] = {}
    for orig_split, fn in (("train", "data/train.jsonl"), ("val", "data/val.jsonl"), ("heldout", "data/heldout.jsonl")):
        for line in (root / fn).read_text(encoding="utf-8").splitlines():
            if line.strip():
                v1_ids[json.loads(line)["task_id"]] = orig_split

    rwt_ids = set(json.loads((root / "extensions/realworld_train/manifest.json").read_text(encoding="utf-8"))["tasks"])
    rwe_ids = set(json.loads((root / "extensions/realworld/manifest.json").read_text(encoding="utf-8"))["tasks"])

    sources = [
        ("v1", root / "tasks", set(v1_ids)),
        ("realworld_train", root / "extensions" / "realworld_train" / "tasks", rwt_ids),
        ("realworld_eval", root / "extensions" / "realworld" / "tasks", rwe_ids),
    ]

    records: list[dict[str, Any]] = []
    seen_task_ids: set[str] = set()
    for corpus, task_root, allowed in sources:
        for spec_path in sorted(task_root.glob("*/*/spec.json")):
            spec = json.loads(spec_path.read_text(encoding="utf-8"))
            tid = str(spec["task_id"])
            if tid not in allowed:
                continue
            if tid in seen_task_ids:
                raise ValueError(f"Duplicate task_id across corpora: {tid}")
            seen_task_ids.add(tid)
            family = str(spec.get("archetype") or spec_path.parent.parent.name)
            raw_vc = spec.get("vuln_classes") or spec.get("primary_vuln_classes") or (
                [spec["vuln_class"]] if spec.get("vuln_class") else []
            )
            if isinstance(raw_vc, str):
                raw_vc = [raw_vc]
            vuln_classes = sorted({str(c) for c in raw_vc if str(c).strip()})
            records.append(
                {
                    "task_id": tid,
                    "family_id": family,
                    "source_corpus": corpus,
                    "v1_original_split": v1_ids.get(tid),
                    "contract_name": str(spec["contract_name"]),
                    "vuln_classes": vuln_classes,
                    "task_dir": str(spec_path.parent.relative_to(root)),
                    "untouched_by_v1_evals": corpus == "realworld_eval",
                }
            )
    return records


def build_split(root: Path = ROOT) -> dict[str, Any]:
    records = _load_admitted_catalog(root)
    if len(records) != EXPECTED_TOTAL_TASKS:
        raise ValueError(f"Expected {EXPECTED_TOTAL_TASKS} admitted tasks, found {len(records)}")

    by_family: dict[str, list[dict[str, Any]]] = {}
    for rec in records:
        by_family.setdefault(rec["family_id"], []).append(rec)

    if len(by_family) != EXPECTED_TOTAL_FAMILIES:
        raise ValueError(f"Expected {EXPECTED_TOTAL_FAMILIES} disjoint families, found {len(by_family)}")

    # Verify every family comes from a single source corpus (0 cross-corpus family collision).
    for fam, items in by_family.items():
        corpora = {item["source_corpus"] for item in items}
        if len(corpora) != 1:
            raise ValueError(f"Family {fam!r} spans multiple corpora: {corpora}")

    unknown_val = VAL_FAMILIES - set(by_family)
    if unknown_val:
        raise ValueError(f"Unknown VAL_FAMILIES: {sorted(unknown_val)}")

    families_out: list[dict[str, Any]] = []
    split_families: dict[str, set[str]] = {"train": set(), "val": set(), "heldout": set()}
    split_tasks: dict[str, list[dict[str, Any]]] = {"train": [], "val": [], "heldout": []}
    split_contracts: dict[str, set[str]] = {"train": set(), "val": set(), "heldout": set()}
    split_vc_counts: dict[str, Counter[str]] = {"train": Counter(), "val": Counter(), "heldout": Counter()}

    for fam in sorted(by_family):
        items = sorted(by_family[fam], key=lambda x: x["task_id"])
        corpus = items[0]["source_corpus"]
        if corpus == "realworld_eval":
            target_split = "heldout"
        elif fam in VAL_FAMILIES:
            target_split = "val"
        else:
            target_split = "train"

        split_families[target_split].add(fam)
        fam_vc = sorted({c for item in items for c in item["vuln_classes"]})
        for item in items:
            split_tasks[target_split].append(item)
            split_contracts[target_split].add(item["contract_name"])
            for c in item["vuln_classes"]:
                split_vc_counts[target_split][c] += 1

        families_out.append(
            {
                "family_id": fam,
                "split": target_split,
                "source_corpus": corpus,
                "untouched_by_v1_evals": corpus == "realworld_eval",
                "task_count": len(items),
                "task_ids": [item["task_id"] for item in items],
                "vuln_classes": fam_vc,
            }
        )

    # Hard pairwise disjointness checks
    assert not (split_families["train"] & split_families["val"])
    assert not (split_families["train"] & split_families["heldout"])
    assert not (split_families["val"] & split_families["heldout"])

    contract_overlaps = {
        "train_val": sorted(split_contracts["train"] & split_contracts["val"]),
        "train_heldout": sorted(split_contracts["train"] & split_contracts["heldout"]),
        "val_heldout": sorted(split_contracts["val"] & split_contracts["heldout"]),
    }
    if any(contract_overlaps.values()):
        raise ValueError(f"Contract name overlap across splits: {contract_overlaps}")

    # Coverage invariants
    train_classes = set(split_vc_counts["train"])
    val_classes = set(split_vc_counts["val"])
    heldout_classes = set(split_vc_counts["heldout"])
    if train_classes != ALL_12_VULN_CLASSES:
        raise ValueError(f"Train missing vulnerability classes: {sorted(ALL_12_VULN_CLASSES - train_classes)}")
    if heldout_classes != ALL_12_VULN_CLASSES:
        raise ValueError(f"Heldout missing vulnerability classes: {sorted(ALL_12_VULN_CLASSES - heldout_classes)}")
    if len(val_classes) < 10:
        raise ValueError(f"Val must cover >=10 vulnerability classes, got {len(val_classes)}")

    # Strict zero-leakage invariant for heldout
    if not all(item["untouched_by_v1_evals"] for item in split_tasks["heldout"]):
        raise ValueError("Every heldout task must come strictly from untouched extensions/realworld/")

    return {
        "schema_version": "solbaxbench.final_family_split.v1",
        "frozen_at_utc": _utc_now(),
        "total_families": len(families_out),
        "total_tasks": len(records),
        "counts": {
            s: {"families": len(split_families[s]), "tasks": len(split_tasks[s]), "vuln_classes": len(split_vc_counts[s])}
            for s in ("train", "val", "heldout")
        },
        "vuln_class_distribution": {
            s: dict(sorted(split_vc_counts[s].items())) for s in ("train", "val", "heldout")
        },
        "invariants": {
            "families_pairwise_disjoint": True,
            "contract_names_pairwise_disjoint": True,
            "train_covers_all_12_classes": True,
            "heldout_covers_all_12_classes": True,
            "val_covers_at_least_10_classes": True,
            "heldout_100pct_untouched_in_v1": True,
        },
        "families": families_out,
        "tasks": {
            s: [
                {
                    "task_id": item["task_id"],
                    "family_id": item["family_id"],
                    "source_corpus": item["source_corpus"],
                    "contract_name": item["contract_name"],
                    "vuln_classes": item["vuln_classes"],
                    "task_dir": item["task_dir"],
                }
                for item in sorted(split_tasks[s], key=lambda x: x["task_id"])
            ]
            for s in ("train", "val", "heldout")
        },
    }


def main() -> int:
    payload = build_split(ROOT)
    SPLIT_OUT.parent.mkdir(parents=True, exist_ok=True)
    FG1_DIR.mkdir(parents=True, exist_ok=True)
    split_text = json.dumps(payload, indent=2) + "\n"
    SPLIT_OUT.write_text(split_text, encoding="utf-8")
    split_sha = _sha256_bytes(split_text.encode("utf-8"))

    freeze = {
        "schema_version": "solbaxbench.fg1_split_freeze.v1",
        "frozen_at_utc": payload["frozen_at_utc"],
        "split_file": "splits/final_family_split.json",
        "split_sha256": split_sha,
        "total_families": payload["total_families"],
        "total_tasks": payload["total_tasks"],
        "counts": payload["counts"],
        "vuln_class_distribution": payload["vuln_class_distribution"],
        "invariants": payload["invariants"],
        "family_lists": {
            s: sorted(f["family_id"] for f in payload["families"] if f["split"] == s)
            for s in ("train", "val", "heldout")
        },
    }
    (FG1_DIR / "split_freeze.json").write_text(json.dumps(freeze, indent=2) + "\n", encoding="utf-8")

    verifier_contract = {
        "schema_version": "solbaxbench.fg1_verifier_contract.v1",
        "recorded_at_utc": payload["frozen_at_utc"],
        "prompt_contract_path": "scripts/prompt_contract.py",
        "prompt_contract_sha256": _sha256_bytes((ROOT / "scripts/prompt_contract.py").read_bytes()),
        "foundry_grader_path": "scripts/foundry_grader.py",
        "foundry_grader_sha256": _sha256_bytes((ROOT / "scripts/foundry_grader.py").read_bytes()),
        "solidity_compiler_pin": "0.8.24",
        "offline_mode": True,
        "ffi": False,
        "timeout_seconds": 30,
        "abi_rule": "expected_abi.issubset(actual_abi)",
        "suite_compile_error_rule": "counted invalid_submission/valid_failure (top-level rate, never invalid_episode)",
        "security_firewall": "SecurityProperties.t.sol strictly excluded from training rewards and SDPO feedback",
    }
    (FG1_DIR / "verifier_contract.json").write_text(json.dumps(verifier_contract, indent=2) + "\n", encoding="utf-8")

    print(
        f"[FG1] Froze splits/final_family_split.json (sha256={split_sha[:12]}...): "
        f"train={payload['counts']['train']}, val={payload['counts']['val']}, heldout={payload['counts']['heldout']}"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
