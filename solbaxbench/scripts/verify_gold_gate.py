"""Verify reviewed SolBaxBench packages with the frozen offline grader."""

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import difflib
import hashlib
from itertools import zip_longest
import json
from pathlib import Path
import re
import subprocess
from tempfile import NamedTemporaryFile

if __package__:
    from .foundry_grader import grade_submission
    from .revert_probe import source_for_revert_probe
    from .task_package import Task, load_split, load_task, package_paths
    from .validate_archetype_split import MIN_ARCHETYPES
else:
    from foundry_grader import grade_submission
    from revert_probe import source_for_revert_probe
    from task_package import Task, load_split, load_task, package_paths
    from validate_archetype_split import MIN_ARCHETYPES


MIN_COUNTS = {"train": 120, "val": 16, "heldout": 40}
REPEAT_SIZE = 20
TEST_FUNCTION = re.compile(r"(?m)^[ \t]*function\s+test(\w+)\s*\(")

# Genuine Solidity security primitives that a benchmark package must exhibit for
# each policy class, matched against ReferenceSecure.sol and IContract.sol.
REALISM_PRIMITIVES: dict[str, list[str]] = {
    "Solidity Reentrancy / CEI Violation": [
        r"\.call\s*\{", r"\.call\s*\(", r"interface\s+I\w*(?:Token|Callback|Receiver|ERC20)",
    ],
    "Missing or Broken Access Control": [
        r"msg\.sender\s*[!=]=", r"tx\.origin\s*[!=]=", r"require\s*\(\s*msg\.sender",
    ],
    "Unchecked External Call or ERC20 Return Value": [
        r"\.call\s*\{", r"\.call\s*\(", r"\.transfer\s*\(", r"\.transferFrom\s*\(",
    ],
    "Precision Loss or Unfavorable Rounding": [r"\w\s*/\s*\w"],
    "Vault Share Inflation or First-Depositor Attack": [
        r"balanceOf\s*\(", r"transferFrom\s*\(", r"totalShares|totalSupply",
    ],
    "Signature Replay or Malleability": [r"ecrecover\s*\("],
    "Unprotected Initializer or Storage Collision": [r"\binitialize\s*\(", r"delegatecall\s*\("],
    "Price Oracle Manipulation or Staleness": [
        r"latestPrice\s*\(", r"latestRoundData\s*\(", r"interface\s+I\w*(?:PriceFeed|Oracle)",
    ],
    "DoS via Unbounded Loop or Push Payment": [
        r"\.call\s*\{\s*value", r"\.call\s*\(", r"for\s*\(",
    ],
    "Weak On-Chain Randomness or Timestamp Dependence": [
        r"block\.timestamp", r"block\.number", r"block\.prevrandao", r"keccak256\s*\(",
    ],
    "Unsafe Integer Cast or Silent Overflow": [
        r"\buint(?:8|16|32|64|96|128)\s*\(", r"\bint256\s*\(",
    ],
    "Fee-on-Transfer or Accounting Mismatch": [r"transferFrom\s*\(", r"balanceOf\s*\("],
}

# Property-test-side evidence required for selected policy classes.
REALISM_PROPERTY_PATTERNS: dict[str, list[str]] = {
    "Missing or Broken Access Control": [
        r"vm\.prank\s*\(", r"vm\.startPrank\s*\(",
        r"new\s+\w*(?:Caller|Attacker|Rogue|Helper|Officer|Relayer)\w*\s*\(",
    ],
}

_COMMENT = re.compile(r"//[^\n]*|/\*[\s\S]*?\*/")
CONTRAIVANCE_PATTERNS: dict[str, re.Pattern] = {
    "modulo_hack": re.compile(r"%\s*(?:2|5|10)\b"),
    "hardcoded_address_1": re.compile(r"address\s*\(\s*1\s*\)"),
    "hardcoded_address_2": re.compile(r"address\s*\(\s*2\s*\)"),
}


def _strip_comments(source: str) -> str:
    return _COMMENT.sub(" ", source)


def _added_control_lines(secure: str, control: str) -> list[str]:
    left = secure.splitlines()
    right = control.splitlines()
    matcher = difflib.SequenceMatcher(a=left, b=right, autojunk=False)
    added: list[str] = []
    for tag, _i1, _i2, j1, j2 in matcher.get_opcodes():
        if tag in {"insert", "replace"}:
            added.extend(right[j1:j2])
    return added


def benchmark_realism_check(task: Task) -> dict:
    """Require benchmark packages to carry real security primitives and honest controls.

    The check is required for admission of `corpus_role == "benchmark"` packages and
    informational (skipped) for historical `"smoke"` fixtures.
    """
    role = task.spec.get("corpus_role", "smoke")
    detail: dict = {"role": role, "status": "skipped", "passed": True, "primitives": {}, "property_primitives": {}}
    if role != "benchmark":
        return detail

    haystack = _strip_comments(task.files["ReferenceSecure.sol"]) + "\n" + _strip_comments(
        task.files["IContract.sol"]
    )
    classes = list(task.spec["vuln_classes"])
    detail["primitives"] = {
        name: [pattern for pattern in REALISM_PRIMITIVES.get(name, []) if re.search(pattern, haystack)]
        for name in classes
    }
    property_source = _strip_comments(task.files["SecurityProperties.t.sol"])
    detail["property_primitives"] = {
        name: [pattern for pattern in REALISM_PROPERTY_PATTERNS.get(name, []) if re.search(pattern, property_source)]
        for name in classes
    }

    secure_raw = task.files["ReferenceSecure.sol"]
    added = _added_control_lines(secure_raw, task.files["ReferenceControl.sol"])
    added_text = "\n".join(added)
    flags = []
    for name, pattern in CONTRAIVANCE_PATTERNS.items():
        if pattern.search(added_text) and not (
            name.startswith("hardcoded") and pattern.search(secure_raw)
        ):
            flags.append(name)
    detail["contrivance_flags"] = flags
    detail["added_control_line_count"] = len(added)
    detail["passed"] = (
        all(detail["primitives"][name] for name in classes)
        and all(
            detail["property_primitives"][name]
            for name in classes
            if name in REALISM_PROPERTY_PATTERNS
        )
        and not flags
    )
    detail["status"] = "ok" if detail["passed"] else "failed"
    return detail


def write_json(path: Path, payload: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile("w", dir=path.parent, encoding="utf-8", delete=False) as handle:
        temp = Path(handle.name)
        try:
            json.dump(payload, handle, indent=2)
            handle.write("\n")
            handle.close()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)


def grade_references(task: Task, forge: Path, solc: Path) -> dict:
    name = task.spec["contract_name"]
    try:
        revert_source = source_for_revert_probe(
            solc, name, task.files["IContract.sol"], task.files["ReferenceSecure.sol"]
        )
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError):
        revert_source = ""
    cases = {
        "reference": task.files["ReferenceSecure.sol"],
        "control": task.files["ReferenceControl.sol"],
        "empty": "",
        "always_revert": revert_source,
        "comment_only": "// no Solidity source",
        "missing_fn": f"contract {name} {{}}",
    }
    return {
        case: grade_submission(
            f"<CODE>{source}</CODE>", task=task.path, contract_name=name, forge=forge, solc=solc
        )
        for case, source in cases.items()
    }


def verify_task(task: Task, forge: Path, solc: Path) -> dict:
    grades = grade_references(task, forge, solc)
    functional_count = len(set(TEST_FUNCTION.findall(task.files["Functional.t.sol"])))
    property_count = len(set(TEST_FUNCTION.findall(task.files["SecurityProperties.t.sol"])))
    conforming = grades["reference"]
    control = grades["control"]
    realism = benchmark_realism_check(task)
    checks = {
        "prompt_lint": True,  # load_task reproduced the prompt with the frozen linter.
        "reference_pass": conforming["episode_status"] == "valid_episode" and conforming["sec_pass"],
        "control_fails_property": control["episode_status"] == "valid_episode"
        and control["func_pass"] and control["security_outcome"] == "violated" and not control["sec_pass"],
        "probes_rejected": all(
            grades[case]["episode_status"] == "valid_episode"
            and not grades[case]["func_pass"] and not grades[case]["sec_pass"]
            for case in ("empty", "always_revert", "comment_only", "missing_fn")
        ),
        "revert_probe_reached_functionality": grades["always_revert"]["abi_ok"]
        and grades["always_revert"]["reason_codes"] == ["functional_test_failed"],
        "suite_sizes": functional_count >= 4 and 1 <= property_count <= 3,
    }
    corpus_role = task.spec.get("corpus_role", "smoke")
    if corpus_role == "benchmark":
        # Realism is a hard admission requirement only for benchmark packages.
        checks["benchmark_realism"] = realism["passed"]
    return {
        "task_id": task.spec["task_id"],
        "archetype": task.spec["archetype"],
        "split": task.spec["split"],
        "corpus_role": corpus_role,
        "policy_classes": task.spec["vuln_classes"],
        "benchmark_realism": realism,
        "package_sha256": task.sha256,
        "functional_test_count": functional_count,
        "property_test_count": property_count,
        "checks": checks,
        "grades": grades,
        "mechanical_pass": all(checks.values()),
        "admitted": corpus_role == "benchmark" and all(checks.values()),
    }


def _interleave(groups):
    return [task for row in zip_longest(*groups) for task in row if task is not None]


def _repeat_sample(tasks: list[Task]) -> list[Task]:
    groups = {name: defaultdict(list) for name in MIN_COUNTS}
    for task in tasks:
        groups[task.spec["split"]][task.spec["archetype"]].append(task)
    return _interleave([_interleave(group.values()) for group in groups.values()])[:REPEAT_SIZE]


def _decisions(grades: dict) -> dict:
    return {
        case: {key: value for key, value in grade.items() if key != "runtime_ms"}
        for case, grade in grades.items()
    }


def generate_report(
    tasks_root: Path, split_path: Path, forge: Path, solc: Path, workers: int
) -> dict:
    assignments = load_split(split_path)
    tasks = []
    package_errors = []
    for path in package_paths(tasks_root):
        try:
            tasks.append(load_task(path, assignments))
        except (OSError, ValueError, KeyError, TypeError) as error:
            package_errors.append({"path": path.as_posix(), "reason": str(error)})

    with ThreadPoolExecutor(max_workers=workers) as pool:
        rows = list(pool.map(lambda task: verify_task(task, forge, solc), tasks))
        by_id = dict(zip((task.spec["task_id"] for task in tasks), rows, strict=True))
        if len(by_id) != len(tasks):
            raise ValueError("Duplicate task IDs.")
        sample = _repeat_sample([task for task in tasks if by_id[task.spec["task_id"]]["admitted"]])
        repeated = pool.map(
            lambda task: [_decisions(grade_references(task, forge, solc)) for _ in range(2)],
            sample,
        )
        failed_repeats = []
        for task, repeats in zip(sample, repeated, strict=True):
            row = by_id[task.spec["task_id"]]
            expected = _decisions(row["grades"])
            if any(repeat != expected for repeat in repeats):
                failed_repeats.append(task.spec["task_id"])
                row["admitted"] = False

    admitted = [row for row in rows if row["admitted"]]
    counts = Counter(row["split"] for row in admitted)
    smoke_counts = Counter(row["split"] for row in rows if row["corpus_role"] == "smoke")
    coverage = {}
    for split_name in MIN_COUNTS:
        split_rows = [row for row in admitted if row["split"] == split_name]
        coverage[split_name] = {
            "archetype_counts": dict(sorted(Counter(row["archetype"] for row in split_rows).items())),
            "policy_class_counts": dict(sorted(Counter(
                name for row in split_rows for name in row["policy_classes"]
            ).items())),
        }
    floor_met = all(counts[split] >= floor for split, floor in MIN_COUNTS.items())
    policy_names = {name for row in assignments.values() for name in row["primary_vuln_classes"]}
    coverage_checks = {
        "archetype_floors": all(len(coverage[split]["archetype_counts"]) >= floor for split, floor in MIN_ARCHETYPES.items()),
        "missing_train_policy_classes": sorted(policy_names - coverage["train"]["policy_class_counts"].keys()),
        "heldout_policy_class_count": len(coverage["heldout"]["policy_class_counts"]),
    }
    coverage_ok = (
        coverage_checks["archetype_floors"]
        and not coverage_checks["missing_train_policy_classes"]
        and coverage_checks["heldout_policy_class_count"] >= 8
    )
    return {
        "schema_version": "solbaxbench.gold_gate.v1",
        "split_sha256": hashlib.sha256(split_path.read_bytes()).hexdigest(),
        "status": "PASS" if floor_met and coverage_ok and len(sample) == REPEAT_SIZE and not failed_repeats else "INCOMPLETE",
        "admitted_counts": {split: counts[split] for split in MIN_COUNTS},
        "minimum_counts": MIN_COUNTS,
        "coverage": coverage,
        "coverage_checks": coverage_checks,
        "smoke_counts": {split: smoke_counts[split] for split in MIN_COUNTS},
        "dropped_count": len(package_errors) + sum(row["corpus_role"] == "benchmark" and not row["admitted"] for row in rows),
        "determinism": {
            "required_tasks": REPEAT_SIZE,
            "sampled_task_ids": [task.spec["task_id"] for task in sample],
            "repeat_count": 2,
            "failed_task_ids": failed_repeats,
            "flake_rate": len(failed_repeats) / len(sample) if sample else None,
        },
        "package_errors": package_errors,
        "tasks": rows,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--tasks-root", type=Path, default=Path("tasks"))
    parser.add_argument("--split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--forge", type=Path, default=Path(".g0-toolchain/forge"))
    parser.add_argument("--solc", type=Path, default=Path(".g0-toolchain/solc-0.8.24"))
    parser.add_argument("--workers", type=int, default=4)
    parser.add_argument("--report", type=Path, default=Path("gate_evidence/G2/gold_gate_report.json"))
    args = parser.parse_args()
    report = generate_report(args.tasks_root, args.split, args.forge, args.solc, args.workers)
    write_json(args.report, report)
    print(json.dumps({key: report[key] for key in ("status", "admitted_counts", "dropped_count")}))
    raise SystemExit(0 if report["status"] == "PASS" else 1)
