"""Freeze the G4 ``24x8`` pilot set: the 24 stratified ``train`` tasks of the shootout slice, nothing else.

``eval_results/shootout/shootout_tasks.jsonl`` already carries 24 stratified train tasks covering all 18 train
archetypes and all 12 security policy classes; the G4 pilot reuses exactly those rows so the A/B comparison runs on a
set that was frozen before any model saw it. This script re-derives every row from ``data/train.jsonl`` (never from a
model output), holds the prompts to their frozen task packages, and fails closed on any contamination:

- 24 rows, no duplicates;
- every train archetype and every security policy class present, each class twice;
- zero ``task_id`` overlap with ``data/val.jsonl``;
- zero archetype overlap with the held-out split, asserted from ``splits/archetype_split.json`` so the held-out file
  is never opened by this step.

Output: ``eval_results/g4_pilot/pilot_tasks_24.jsonl`` plus a manifest recording the counts and hashes.
"""

from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
SHOOTOUT_TASKS = ROOT / "eval_results" / "shootout" / "shootout_tasks.jsonl"
TRAIN = ROOT / "data" / "train.jsonl"
VAL = ROOT / "data" / "val.jsonl"
SPLIT = ROOT / "splits" / "archetype_split.json"
TASKS_ROOT = ROOT / "tasks"
OUT_DIR = ROOT / "eval_results" / "g4_pilot"
EXPECTED = 24
POLICY_QUOTA = 2


def _rows(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def build() -> tuple[list[dict], dict]:
    slice_rows = [row for row in _rows(SHOOTOUT_TASKS) if row.get("split") == "train"]
    if len(slice_rows) != EXPECTED:
        raise SystemExit(f"{SHOOTOUT_TASKS} holds {len(slice_rows)} train rows, expected {EXPECTED}")

    train = {row["task_id"]: row for row in _rows(TRAIN)}
    val = {row["task_id"]: row for row in _rows(VAL)}
    split = json.loads(SPLIT.read_text(encoding="utf-8"))
    archetype_split = {entry["archetype_id"]: entry["split"] for entry in split["archetypes"]}
    train_archetypes = {name for name, value in archetype_split.items() if value == "train"}
    heldout_archetypes = {name for name, value in archetype_split.items() if value == "heldout"}

    rows: list[dict] = []
    for source in sorted(slice_rows, key=lambda row: (row["archetype"], row["task_id"])):
        task_id = source["task_id"]
        if task_id in val:
            raise SystemExit(f"pilot task {task_id} also appears in data/val.jsonl")
        if task_id not in train:
            raise SystemExit(f"pilot task {task_id} is not in data/train.jsonl")
        if source["archetype"] not in train_archetypes:
            raise SystemExit(f"pilot archetype {source['archetype']} is not a train archetype")
        if source["archetype"] in heldout_archetypes:
            raise SystemExit(f"pilot archetype {source['archetype']} is held out")
        frozen = train[task_id]
        if frozen["prompt"] != source["prompt"]:
            raise SystemExit(f"pilot task {task_id} prompt differs from data/train.jsonl")
        task_dir = TASKS_ROOT / source["archetype"] / task_id
        spec = json.loads((task_dir / "spec.json").read_text(encoding="utf-8"))
        if spec["contract_name"] != source["contract_name"]:
            raise SystemExit(f"pilot task {task_id} contract_name differs from its task package")
        rows.append(
            {
                "task_id": task_id,
                "archetype": source["archetype"],
                "split": "train",
                "contract_name": spec["contract_name"],
                "vuln_class": source["vuln_class"],
                "vuln_classes": list(spec["vuln_classes"]),
                "allowed_imports": list(spec.get("allowed_imports", [])),
                "task_path": task_dir.relative_to(ROOT).as_posix(),
                "prompt": frozen["prompt"],
                "prompt_sha256": hashlib.sha256(
                    json.dumps(frozen["prompt"], sort_keys=True).encode("utf-8")
                ).hexdigest(),
            }
        )

    task_ids = [row["task_id"] for row in rows]
    if len(set(task_ids)) != EXPECTED:
        raise SystemExit(f"pilot set holds {len(set(task_ids))} distinct tasks, expected {EXPECTED}")
    archetypes = Counter(row["archetype"] for row in rows)
    policies = Counter(row["vuln_class"] for row in rows)
    if set(archetypes) != train_archetypes:
        raise SystemExit(f"pilot set misses archetypes {sorted(train_archetypes - set(archetypes))}")
    if set(policies) != set(split["security_policy_names"]):
        raise SystemExit(f"pilot set misses policy classes {sorted(set(split['security_policy_names']) - set(policies))}")
    off_quota = {name: count for name, count in policies.items() if count != POLICY_QUOTA}
    if off_quota:
        raise SystemExit(f"pilot set policy quotas are not {POLICY_QUOTA}: {off_quota}")

    manifest = {
        "schema_version": "solbaxbench.g4_pilot_set.v1",
        "source": SHOOTOUT_TASKS.relative_to(ROOT).as_posix(),
        "source_sha256": _sha256(SHOOTOUT_TASKS),
        "dataset": TRAIN.relative_to(ROOT).as_posix(),
        "dataset_sha256": _sha256(TRAIN),
        "val_sha256": _sha256(VAL),
        "split_sha256": _sha256(SPLIT),
        "tasks": len(rows),
        "archetypes": len(archetypes),
        "security_classes": len(policies),
        "policy_quota": POLICY_QUOTA,
        "per_archetype": dict(sorted(archetypes.items())),
        "per_vuln_class": dict(sorted(policies.items())),
        "val_task_ids": sorted(val),
        "val_overlap": sorted(set(task_ids) & set(val)),
        "heldout_check": "architectural: splits/archetype_split.json has no pilot archetype in the heldout split",
        "heldout_archetype_overlap": sorted({row["archetype"] for row in rows} & heldout_archetypes),
        "prompt_set_sha256": hashlib.sha256(
            "\n".join(row["prompt_sha256"] for row in rows).encode("utf-8")
        ).hexdigest(),
    }
    return rows, manifest


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, default=OUT_DIR / "pilot_tasks_24.jsonl")
    parser.add_argument("--manifest", type=Path, default=OUT_DIR / "pilot_set_manifest.json")
    args = parser.parse_args(argv)

    rows, manifest = build()
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with open(args.output, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
    args.manifest.write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    sys.stdout.write(
        f"{len(rows)} train tasks, {manifest['archetypes']} archetypes, "
        f"{manifest['security_classes']} security classes at quota {manifest['policy_quota']}; "
        f"val overlap {len(manifest['val_overlap'])}, held-out archetype overlap "
        f"{len(manifest['heldout_archetype_overlap'])}; wrote {args.output}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
