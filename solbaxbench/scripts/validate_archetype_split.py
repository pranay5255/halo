"""Verify the frozen archetype and security-policy coverage contract."""

import argparse
import hashlib
import json
from pathlib import Path
import re


MIN_ARCHETYPES = {"train": 14, "val": 2, "heldout": 4}


def validate_split(path: Path) -> dict:
    payload = path.read_bytes()
    document = json.loads(payload)
    if document["schema_version"] != "solbaxbench.archetype_split.v1":
        raise ValueError("Unsupported archetype split schema.")

    policy_names = set(document["security_policy_names"])
    if len(policy_names) != 12 or len(document["security_policy_names"]) != 12:
        raise ValueError("Expected 12 distinct policy names.")

    assigned: set[str] = set()
    summaries = {
        split: {"archetype_count": 0, "target_task_count": 0, "policy_names": set()}
        for split in MIN_ARCHETYPES
    }
    for row in document["archetypes"]:
        archetype = row["archetype_id"]
        if not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", archetype):
            raise ValueError(f"Invalid archetype ID: {archetype!r}")
        if archetype in assigned:
            raise ValueError(f"Archetype assigned more than once: {archetype}")
        assigned.add(archetype)

        split = row["split"]
        if split not in summaries:
            raise ValueError(f"Unknown split for {archetype}: {split}")
        target = row["target_task_count"]
        if type(target) is not int or not 10 <= target <= 12:
            raise ValueError(f"Expected 10–12 tasks for {archetype}.")
        coverage = row["primary_vuln_classes"]
        if not coverage or len(set(coverage)) != len(coverage) or set(coverage) - policy_names:
            raise ValueError(f"Invalid security-policy coverage for {archetype}.")
        if not row["description"].strip():
            raise ValueError(f"Missing domain summary for {archetype}.")

        summaries[split]["archetype_count"] += 1
        summaries[split]["target_task_count"] += target
        summaries[split]["policy_names"].update(coverage)

    for split, minimum in MIN_ARCHETYPES.items():
        if summaries[split]["archetype_count"] < minimum:
            raise ValueError(f"{split} has fewer than {minimum} archetypes.")
    if summaries["train"]["policy_names"] != policy_names:
        raise ValueError("Training must cover every security policy.")
    if len(summaries["heldout"]["policy_names"]) < 8:
        raise ValueError("Held-out coverage must include at least eight security policies.")

    for summary in summaries.values():
        summary["policy_names"] = sorted(summary["policy_names"])
        summary["policy_count"] = len(summary["policy_names"])
    return {
        "task_id": "T1.1",
        "split_path": path.as_posix(),
        "sha256": hashlib.sha256(payload).hexdigest(),
        "archetype_sets_pairwise_disjoint": True,
        "splits": summaries,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("split", type=Path)
    args = parser.parse_args()
    print(json.dumps(validate_split(args.split), indent=2))
