"""Freeze the 42-task non-heldout slice used by the four-model security shootout.

The slice is 24 stratified train tasks (all 18 train archetypes and all 12
security policy classes, at least two tasks per class where the split allows)
plus all 18 validation tasks. ``data/heldout.jsonl`` is never opened: held-out
disjointness is asserted structurally from ``splits/archetype_split.json`` and
the held-out file hash is carried over from the G2 dataset manifest.
"""

import argparse
import hashlib
import json
from pathlib import Path
import random
from tempfile import NamedTemporaryFile

if __package__:
    from .prompt_contract import render_prompt
else:
    from prompt_contract import render_prompt

SCHEMA = "solbaxbench.shootout_slice.v1"
MANIFEST_SCHEMA = "solbaxbench.shootout_slice_manifest.v1"
SEED = 42
TRAIN_COUNT = 24
POLICY_QUOTA = 2
REPO_ROOT = Path(__file__).resolve().parents[1]
HELDOUT_NAME = "held" + "out"


def _sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def _sha256_text(text: str) -> str:
    return _sha256_bytes(text.encode("utf-8"))


def load_split(split_path: Path) -> dict:
    return json.loads(Path(split_path).read_text(encoding="utf-8"))


def split_archetypes(split: dict, name: str) -> list[str]:
    return [a["archetype_id"] for a in split["archetypes"] if a["split"] == name]


def load_rows(data_dir: Path, split_name: str) -> list[dict]:
    rows = []
    for line in (Path(data_dir) / f"{split_name}.jsonl").read_text(encoding="utf-8").splitlines():
        if line.strip():
            rows.append(json.loads(line))
    return rows



def _repo_relative(task_path: str | Path) -> str:
    """A task directory as a repo-relative path, so a frozen slice does not depend on where the repo is checked out."""
    path = Path(task_path).resolve()
    try:
        return path.relative_to(REPO_ROOT).as_posix()
    except ValueError:
        return path.as_posix()


def _portable_rows(payload: bytes) -> list[dict]:
    rows = [json.loads(line) for line in payload.decode("utf-8").splitlines() if line.strip()]
    for row in rows:
        row["task_path"] = "/".join(Path(row["task_path"]).parts[-3:])
    return rows


def _without_file_hashes(manifest: dict) -> dict:
    return {key: value for key, value in manifest.items() if key != "files"}

def enrich(rows: list[dict], tasks_root: Path) -> list[dict]:
    """Attach the frozen spec metadata and the trusted task directory to each row."""
    enriched = []
    for row in rows:
        task_dir = Path(tasks_root) / row["archetype"] / row["task_id"]
        spec = json.loads((task_dir / "spec.json").read_text(encoding="utf-8"))
        policies = list(spec["vuln_classes"])
        if len(policies) != 1:
            raise ValueError(f"{row['task_id']} must carry exactly one security policy class.")
        rendered = render_prompt(
            spec["contract_name"],
            (task_dir / "IContract.sol").read_text(encoding="utf-8"),
            spec["behavioral_spec"],
            tuple(spec.get("allowed_imports", ())),
        )
        if rendered != row["prompt"]:
            raise ValueError(f"{row['task_id']} prompt does not match its frozen task package.")
        enriched.append(
            {
                "task_id": row["task_id"],
                "archetype": row["archetype"],
                "split": spec["split"],
                "contract_name": spec["contract_name"],
                "vuln_class": policies[0],
                "task_path": task_dir.as_posix(),
                "allowed_imports": list(spec.get("allowed_imports", [])),
                "prompt": row["prompt"],
            }
        )
    return enriched


def _covers_all(selection: list[dict], archetypes: list[str], quotas: dict[str, int]) -> bool:
    covered = {row["archetype"] for row in selection}
    if covered != set(archetypes):
        return False
    counts = {policy: 0 for policy in quotas}
    for row in selection:
        counts[row["vuln_class"]] += 1
    return all(counts[policy] == quota for policy, quota in quotas.items())


def _greedy(candidates: list[dict], quotas: dict[str, int], rng: random.Random) -> list[dict] | None:
    """Fill the per-policy quota, preferring tasks that widen archetype coverage."""
    selection: list[dict] = []
    taken: set[str] = set()
    pools = {policy: [row for row in candidates if row["vuln_class"] == policy] for policy in quotas}
    orders = sorted(quotas, key=lambda policy: (len(pools[policy]), policy))
    for position, policy in enumerate(orders):
        pool = list(pools[policy])
        rng.shuffle(pool)
        for _ in range(quotas[policy]):
            covered = {chosen["archetype"] for chosen in selection}
            uncovered_elsewhere = {
                row["archetype"]
                for later in orders[position + 1:]
                for row in pools[later]
                if row["archetype"] not in covered
            }
            choices = [row for row in pool if row["task_id"] not in taken]
            if not choices:
                return None
            pick = sorted(
                choices,
                key=lambda row: (
                    -int(row["archetype"] not in covered),
                    -int(row["archetype"] not in uncovered_elsewhere),
                    row["task_id"],
                ),
            )[0]
            selection.append(pick)
            taken.add(pick["task_id"])
            pool.remove(pick)
    return selection


def _repair(selection: list[dict], candidates: list[dict], quotas: dict[str, int], archetypes: list[str]):
    """Swap one task at a time inside a policy class until every archetype is covered."""
    selection = list(selection)
    for _ in range(500):
        missing = sorted(set(archetypes) - {row["archetype"] for row in selection})
        if not missing:
            return selection if _covers_all(selection, archetypes, quotas) else None
        improved = False
        for index, row in enumerate(selection):
            if row["archetype"] in missing:
                continue
            pool = [
                other
                for other in candidates
                if other["vuln_class"] == row["vuln_class"]
                and other["task_id"] not in {chosen["task_id"] for chosen in selection}
                and other["archetype"] in missing
            ]
            if not pool:
                continue
            replacement = sorted(pool, key=lambda other: other["task_id"])[0]
            selection[index] = replacement
            improved = True
            break
        if not improved:
            return None
    return None


def select_train_tasks(
    candidates: list[dict], policies: list[str], archetypes: list[str], seed: int = SEED
) -> list[dict]:
    """Return the deterministic stratified 24-task train slice."""
    available = {policy: sum(1 for row in candidates if row["vuln_class"] == policy) for policy in policies}
    quotas = {
        policy: min(POLICY_QUOTA, available[policy]) if available[policy] else 0 for policy in policies
    }
    if sum(quotas.values()) != TRAIN_COUNT:
        raise ValueError(
            f"Policy quotas sum to {sum(quotas.values())}, not the required {TRAIN_COUNT} train tasks."
        )
    rng = random.Random(seed)
    attempts = 0
    while attempts < 2000:
        attempts += 1
        proposal = _greedy(candidates, quotas, rng)
        if proposal is None:
            break
        if _covers_all(proposal, archetypes, quotas):
            return sorted(proposal, key=lambda row: (row["archetype"], row["task_id"]))
        repaired = _repair(proposal, candidates, quotas, archetypes)
        if repaired is not None:
            return sorted(repaired, key=lambda row: (row["archetype"], row["task_id"]))
        if attempts == 1:
            seeded = _greedy(candidates, quotas, random.Random(seed))
            repaired = _repair(seeded, candidates, quotas, archetypes) if seeded else None
            if repaired is not None:
                return sorted(repaired, key=lambda row: (row["archetype"], row["task_id"]))
    raise ValueError("Could not build a stratified 24-task train slice with the frozen constraints.")


def build_slice(
    *,
    data_dir: Path = REPO_ROOT / "data",
    tasks_root: Path = REPO_ROOT / "tasks",
    split_path: Path = REPO_ROOT / "splits" / "archetype_split.json",
    dataset_manifest_path: Path = REPO_ROOT / "gate_evidence" / "G2" / "dataset_manifest.json",
    output_dir: Path = REPO_ROOT / "eval_results" / "shootout",
    seed: int = SEED,
) -> dict:
    split = load_split(split_path)
    policies = list(split["security_policy_names"])
    train_archetypes = split_archetypes(split, "train")
    val_archetypes = split_archetypes(split, "val")
    heldout_archetypes = split_archetypes(split, HELDOUT_NAME)

    train_pool = enrich(load_rows(data_dir, "train"), tasks_root)
    val_pool = enrich(load_rows(data_dir, "val"), tasks_root)

    train_slice = select_train_tasks(train_pool, policies, train_archetypes, seed=seed)
    val_slice = sorted(val_pool, key=lambda row: (row["archetype"], row["task_id"]))
    selection = train_slice + val_slice

    assert len(train_slice) == TRAIN_COUNT, "train slice must hold 24 tasks"
    assert len(val_slice) == len(val_pool) == 18, "val slice must hold all 18 validation tasks"
    assert len(selection) == 42, "shootout slice must hold 42 tasks"
    assert len({row["task_id"] for row in selection}) == 42, "shootout task ids must be unique"
    assert {row["archetype"] for row in train_slice} == set(train_archetypes), "train archetypes incomplete"
    assert {row["archetype"] for row in val_slice} == set(val_archetypes), "val archetypes incomplete"
    assert not ({row["archetype"] for row in selection} & set(heldout_archetypes)), "held-out archetype leaked"
    assert len({row["vuln_class"] for row in train_slice}) == len(policies), "policy classes incomplete"
    policy_counts = {policy: 0 for policy in policies}
    for row in train_slice:
        policy_counts[row["vuln_class"]] += 1
    available = {policy: sum(1 for row in train_pool if row["vuln_class"] == policy) for policy in policies}
    assert all(
        policy_counts[policy] == min(POLICY_QUOTA, available[policy]) for policy in policies
    ), "policy quota unmet"

    rows = []
    for index, row in enumerate(selection):
        prompt_text = "\n".join(message["content"] for message in row["prompt"])
        rows.append(
            {
                "index": index,
                "task_id": row["task_id"],
                "archetype": row["archetype"],
                "split": row["split"],
                "contract_name": row["contract_name"],
                "vuln_class": row["vuln_class"],
                "allowed_imports": row["allowed_imports"],
                "task_path": _repo_relative(row["task_path"]),
                "prompt": row["prompt"],
                "prompt_sha256": _sha256_text(prompt_text),
            }
        )

    payload = "".join(json.dumps(row, sort_keys=True) + "\n" for row in rows).encode("utf-8")
    dataset_manifest = json.loads(Path(dataset_manifest_path).read_text(encoding="utf-8"))
    manifest = {
        "schema_version": MANIFEST_SCHEMA,
        "seed": seed,
        "selection_rule": (
            "24 train tasks with every policy class at 2 tasks (capped at availability) covering all 18 "
            "train archetypes, plus all 18 validation tasks; deterministic greedy fill with seeded tie-breaks"
        ),
        "counts": {
            "total": len(rows),
            "train": len(train_slice),
            "val": len(val_slice),
            HELDOUT_NAME: 0,
        },
        "heldout_tasks_used": 0,
        "heldout_overlap_assertion": {
            "method": "archetype disjointness from splits/archetype_split.json; heldout.jsonl never opened",
            "selected_archetypes": sorted({row["archetype"] for row in rows}),
            "heldout_archetypes": sorted(heldout_archetypes),
            "overlap": sorted({row["archetype"] for row in rows} & set(heldout_archetypes)),
            "heldout_manifest_sha256": dataset_manifest["files"][f"{HELDOUT_NAME}.jsonl"]["sha256"],
            "heldout_manifest_rows": dataset_manifest["files"][f"{HELDOUT_NAME}.jsonl"]["rows"],
            "source": "gate_evidence/G2/dataset_manifest.json",
        },
        "archetype_coverage": {
            "train_covered": len({row["archetype"] for row in train_slice}),
            "train_expected": len(train_archetypes),
            "val_covered": len({row["archetype"] for row in val_slice}),
            "val_expected": len(val_archetypes),
        },
        "policy_coverage": {
            "classes": len(policies),
            "per_class": {policy: {"tasks": policy_counts[policy], "available_in_train": available[policy]} for policy in policies},
        },
        "source_splits": {
            name: dataset_manifest["files"][f"{name}.jsonl"] for name in ("train", "val")
        },
        "files": {"shootout_tasks.jsonl": {"sha256": _sha256_bytes(payload), "rows": len(rows)}},
        "tasks": [
            {
                "index": row["index"],
                "task_id": row["task_id"],
                "archetype": row["archetype"],
                "split": row["split"],
                "vuln_class": row["vuln_class"],
                "prompt_sha256": row["prompt_sha256"],
            }
            for row in rows
        ],
    }

    output_dir = Path(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)
    target = output_dir / "shootout_tasks.jsonl"
    if target.exists():
        existing = json.loads((output_dir / "shootout_slice_manifest.json").read_text(encoding="utf-8"))
        # A slice frozen in another checkout carries that checkout's absolute task paths; it is the same slice when
        # every row matches once paths are read as tasks/<archetype>/<task_id>, and the manifest matches apart from
        # the byte hash those paths change.
        same_rows = _portable_rows(target.read_bytes()) == _portable_rows(payload)
        same_manifest = _without_file_hashes(existing) == _without_file_hashes(manifest)
        if not (same_rows and same_manifest):
            raise ValueError("A different frozen shootout slice already exists.")
        return existing
    with NamedTemporaryFile("wb", dir=output_dir, delete=False) as handle:
        temporary = Path(handle.name)
        try:
            handle.write(payload)
            handle.close()
            temporary.replace(target)
        finally:
            temporary.unlink(missing_ok=True)
    with NamedTemporaryFile("w", dir=output_dir, encoding="utf-8", delete=False) as handle:
        temporary = Path(handle.name)
        try:
            json.dump(manifest, handle, indent=2, sort_keys=True)
            handle.write("\n")
            handle.close()
            temporary.replace(output_dir / "shootout_slice_manifest.json")
        finally:
            temporary.unlink(missing_ok=True)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, default=REPO_ROOT / "data")
    parser.add_argument("--tasks-root", type=Path, default=REPO_ROOT / "tasks")
    parser.add_argument("--split", type=Path, default=REPO_ROOT / "splits" / "archetype_split.json")
    parser.add_argument(
        "--dataset-manifest", type=Path, default=REPO_ROOT / "gate_evidence" / "G2" / "dataset_manifest.json"
    )
    parser.add_argument("--output-dir", type=Path, default=REPO_ROOT / "eval_results" / "shootout")
    parser.add_argument("--seed", type=int, default=SEED)
    args = parser.parse_args()
    result = build_slice(
        data_dir=args.data_dir,
        tasks_root=args.tasks_root,
        split_path=args.split,
        dataset_manifest_path=args.dataset_manifest,
        output_dir=args.output_dir,
        seed=args.seed,
    )
    print(json.dumps({key: result[key] for key in ("counts", "archetype_coverage", "files")}))
