"""Export frozen Halo JSONL only after the G2 gold gate and leakage checks pass."""

import argparse
import hashlib
from itertools import combinations
import json
from pathlib import Path
import re
from tempfile import NamedTemporaryFile

if __package__:
    from .task_package import FILES, Task, load_split, load_task, package_paths
    from .verify_gold_gate import MIN_COUNTS, REPEAT_SIZE, write_json
else:
    from task_package import FILES, Task, load_split, load_task, package_paths
    from verify_gold_gate import MIN_COUNTS, REPEAT_SIZE, write_json


THRESHOLD = 0.7
TOKEN = re.compile(r"""(?P<comment>//[^\r\n]*|/\*[\s\S]*?\*/)|"(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*'|\w+|[^\s]""")


def _fingerprint(text: str) -> tuple[tuple[str, ...], set[tuple[str, ...]]]:
    tokens = tuple(match.group() for match in TOKEN.finditer(text) if match.lastgroup != "comment")
    return tokens, {tokens[index:index + 5] for index in range(max(1, len(tokens) - 4))} if tokens else set()


def _fingerprints(groups: dict[str, list[Task]], code_files: list[str]) -> dict:
    return {
        task.spec["task_id"]: {
            # Compare the behavior and interface without the shared instructions or contract name.
            "prompt": _fingerprint(task.spec["behavioral_spec"] + "\n" + task.files["IContract.sol"]),
            **{name: _fingerprint(task.files[name]) for name in code_files},
        }
        for tasks in groups.values()
        for task in tasks
    }


def _overlaps(a: str, b: str, fingerprints: dict):
    for kind, (tokens_a, shingles_a) in fingerprints[a].items():
        tokens_b, shingles_b = fingerprints[b][kind]
        shared = len(shingles_a & shingles_b)
        union = len(shingles_a) + len(shingles_b) - shared
        similarity = shared / union if union else 0
        if tokens_a == tokens_b or similarity > THRESHOLD:
            yield kind, similarity


def find_within_split_duplicates(groups: dict[str, list[Task]]) -> tuple[int, list[dict]]:
    fingerprints = _fingerprints(groups, ["ReferenceSecure.sol", "ReferenceControl.sol"])
    findings = []
    checked = 0
    for split_name, tasks in groups.items():
        for left, right in combinations(tasks, 2):
            a, b = left.spec["task_id"], right.spec["task_id"]
            checked += 1
            for kind, similarity in _overlaps(a, b, fingerprints):
                findings.append({"split": split_name, "task_ids": [a, b], "kind": kind, "similarity": similarity})
    return checked, findings


def check_leakage(groups: dict[str, list[Task]]) -> int:
    fingerprints = _fingerprints(groups, [name for name in FILES if name.endswith(".sol")])
    checked = 0
    for first, second in combinations(groups, 2):
        for field in ("archetype", "contract_name", "source_lineage"):
            left = {task.spec[field].strip().casefold() for task in groups[first]}
            right = {task.spec[field].strip().casefold() for task in groups[second]}
            if left & right:
                raise ValueError(f"{field} overlaps between {first} and {second}.")

        for left in groups[first]:
            for right in groups[second]:
                a, b = left.spec["task_id"], right.spec["task_id"]
                for kind, similarity in _overlaps(a, b, fingerprints):
                    raise ValueError(f"Cross-split {kind} overlap: {a} and {b} ({similarity:.3f}).")
                checked += 1
    return checked


def _jsonl_row(task: Task) -> dict:
    spec = task.spec
    row = {"prompt": task.prompt, "task_id": spec["task_id"], "archetype": spec["archetype"]}
    if spec["split"] != "train":
        package_path = f"{spec['archetype']}/{spec['task_id']}"
        row["task_path_sha256"] = hashlib.sha256(package_path.encode()).hexdigest()
    return row


def build_datasets(
    tasks_root: Path, split: Path, gold_report: Path, output: Path, manifest_path: Path
) -> dict:
    gold_bytes = gold_report.read_bytes()
    report = json.loads(gold_bytes)
    if report["schema_version"] != "solbaxbench.gold_gate.v1" or report["status"] != "PASS":
        raise ValueError("A passing G2 gold-gate report is required for a dataset freeze.")
    if report["split_sha256"] != hashlib.sha256(split.read_bytes()).hexdigest():
        raise ValueError("The frozen split differs from the split used for gold verification.")
    repeat = report["determinism"]
    if len(set(repeat["sampled_task_ids"])) != REPEAT_SIZE or repeat["repeat_count"] != 2 or repeat["failed_task_ids"]:
        raise ValueError("Gold-gate repeat evidence is incomplete.")
    coverage = report["coverage_checks"]
    if not coverage["archetype_floors"] or coverage["missing_train_policy_classes"] or coverage["heldout_policy_class_count"] < 8:
        raise ValueError("G2 archetype or policy coverage is incomplete.")

    assignments = load_split(split)
    admitted = {row["task_id"]: row for row in report["tasks"] if row["admitted"]}
    groups: dict[str, list[Task]] = {split_name: [] for split_name in MIN_COUNTS}
    loaded: set[str] = set()
    for path in package_paths(tasks_root):
        row = admitted.get(path.name)
        if row is None:
            continue
        task = load_task(path, assignments)
        if task.spec.get("corpus_role", "smoke") != "benchmark":
            raise ValueError(f"Smoke fixture listed as a benchmark admission: {path}")
        if path.name in loaded or task.sha256 != row["package_sha256"]:
            raise ValueError(f"Duplicate or changed admitted package: {path}")
        loaded.add(path.name)
        groups[task.spec["split"]].append(task)
    if loaded != set(admitted) or any(len(groups[key]) < floor for key, floor in MIN_COUNTS.items()):
        raise ValueError("Local packages do not match the admitted count or IDs.")
    checked = check_leakage(groups)
    within_checked, duplicates = find_within_split_duplicates(groups)
    if duplicates:
        first = duplicates[0]
        a, b = first["task_ids"]
        raise ValueError(
            f"{len(duplicates)} within-split overlaps. First: {first['split']} {first['kind']} "
            f"overlap between {a} and {b} ({first['similarity']:.3f})."
        )

    data = {
        split_name: "".join(
            json.dumps(_jsonl_row(task), ensure_ascii=False) + "\n"
            for task in sorted(tasks, key=lambda task: task.spec["task_id"])
        ).encode()
        for split_name, tasks in groups.items()
    }
    manifest = {
        "schema_version": "solbaxbench.dataset_manifest.v1",
        "gold_report_sha256": hashlib.sha256(gold_bytes).hexdigest(),
        "split_sha256": report["split_sha256"],
        "admitted_task_ids": sorted(loaded),
        "cross_split_pairs_checked": checked,
        "within_split_pairs_checked": within_checked,
        "jaccard_threshold": THRESHOLD,
        "files": {
            f"{split_name}.jsonl": {"sha256": hashlib.sha256(payload).hexdigest(), "rows": len(groups[split_name])}
            for split_name, payload in data.items()
        },
    }
    if manifest_path.exists():
        if json.loads(manifest_path.read_bytes()) != manifest:
            raise ValueError("A different dataset freeze already exists.")
        if any((output / f"{name}.jsonl").read_bytes() != payload for name, payload in data.items()):
            raise ValueError("An existing frozen export differs from its manifest.")
        return manifest
    output.mkdir(parents=True, exist_ok=True)
    for name, payload in data.items():
        with NamedTemporaryFile("wb", dir=output, delete=False) as handle:
            temp = Path(handle.name)
            try:
                handle.write(payload)
                handle.close()
                temp.replace(output / f"{name}.jsonl")
            finally:
                temp.unlink(missing_ok=True)
    write_json(manifest_path, manifest)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tasks-root", type=Path, default=Path("tasks"))
    parser.add_argument("--split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--gold-report", type=Path, default=Path("gate_evidence/G2/gold_gate_report.json"))
    parser.add_argument("--output", type=Path, default=Path("data"))
    parser.add_argument("--manifest", type=Path, default=Path("gate_evidence/G2/dataset_manifest.json"))
    args = parser.parse_args()
    try:
        manifest = build_datasets(args.tasks_root, args.split, args.gold_report, args.output, args.manifest)
    except ValueError as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps(manifest["files"]))
