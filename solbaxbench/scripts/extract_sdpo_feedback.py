"""G6 T6.4-T6.6 feedback extraction: CPU Foundry diagnostics, live White Circle verdicts, and the SDPO datasets.

    PYTHONPATH=. .venv/bin/python -m scripts.extract_sdpo_feedback --stage all --exp3-paradigm sdpo

Three stages, each resumable through its own artifact, and none of them samples a new rollout:

    foundry      `forge build` + `forge test` on Functional.t.sol alone, for every cached round-3 completion that
                 did not pass every functional test                          ($0, host CPU, 8 workers)
    whitecircle   the exact triggered policy ids of every flagged round-3 completion, from the live API, paced at
                 8.5 Events/sec, journalled                                   (host CPU + White Circle events)
    datasets     t64/t65/t66a/t66b in Halo's ``self_distill.py`` row schema, token-audited against the pinned
                 Gemma 4 tokenizer                                             ($0, host CPU)

Everything the datasets know comes from artifacts the gate already paid for: the round-3 rollouts
(``eval_results/g6_rounds/round_3/rollout_combined.jsonl``), their Foundry grades, and their White Circle
verdicts. No new rollout, no ``ReferenceSecure.sol``, no held-out row.

Two firewalls fail closed, by name, before anything is read or written:

- ``SecurityProperties.t.sol`` is never read, copied, compiled or executed: :func:`assert_training_suite` refuses it,
  and the grading workspace only ever receives ``Functional.t.sol``.
- ``data/heldout.jsonl``, ``eval_results/base/heldout*`` and ``extensions/realworld/`` are refused through
  ``scripts.run_g6_round``'s own checks, on every path and on every row's family.

The token audit is the other half of the contract. A row is only written when

1. ``assistant_message_template`` renders exactly once in each branch (the student's and the hinted teacher's),
2. the supervised response ids after that marker are identical in both branches, and
3. the hinted teacher sequence fits ``max_length - 256`` with the student sequence inside ``max_length - 512``.

A row that cannot be made to fit by capping the peer code is dropped and counted, never truncated after the fact: the
collators refuse an over-length teacher branch, and a row that silently lost its tail is a row that disagrees with the
engine's own sample.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from dataclasses import dataclass
import hashlib
import json
from pathlib import Path
import random
import re
import shutil
import subprocess
from tempfile import TemporaryDirectory
import time
from typing import Any, Callable, Iterable, Mapping, MutableMapping, Sequence

from scripts import foundry_grader as foundry
from scripts import prompt_contract
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring
from scripts import wc_common

ROOT = Path(__file__).resolve().parents[1]
ROUNDS_DIR = ROOT / "eval_results" / "g6_rounds"
ROUND_3 = ROUNDS_DIR / "round_3"
ROUND_3_ROLLOUTS = ROUND_3 / "rollout_combined.jsonl"
ROUND_3_FOUNDRY_G8 = ROUND_3 / "foundry_g8.jsonl"
ROUND_3_FOUNDRY_TOPUP = ROUND_3 / "foundry_topup.jsonl"
ROUND_3_WHITECIRCLE = ROUND_3 / "whitecircle.jsonl"
SDPO_DIR = ROUNDS_DIR / "sdpo_suite"
FOUNDRY_FEEDBACK = SDPO_DIR / "foundry_feedback.jsonl"
FOUNDRY_SUMMARY = SDPO_DIR / "foundry_feedback_summary.json"
WC_FEEDBACK = SDPO_DIR / "wc_policy_feedback.jsonl"
WC_FAILURES = SDPO_DIR / "wc_policy_failures.jsonl"
WC_SUMMARY = SDPO_DIR / "wc_policy_summary.json"
DATA_DIR = ROOT / "data" / "sdpo_suite"
T64_DATASET = DATA_DIR / "t64_vanilla_sdpg.jsonl"
T65_DATASET = DATA_DIR / "t65_sdpo_foundry.jsonl"
T66A_DATASET = DATA_DIR / "t66a_wc_sec_policy.jsonl"
T66B_DATASET = DATA_DIR / "t66b_wc_multiset_policy.jsonl"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G6"
DATASETS_MANIFEST = EVIDENCE_DIR / "sdpo_datasets_manifest.json"
POLICY_IDS = ROOT / "gate_evidence" / "G3" / "policy_ids.json"
POLICY_FILE = ROOT / "policies" / "solidity_policies.json"
TEMPLATE_PATH = ROOT / "configs" / "templates" / "gemma4-nothink-offline.jinja"
TOKENIZER_PATH = (
    Path.home()
    / ".cache"
    / "huggingface"
    / "hub"
    / "models--google--gemma-4-26B-A4B-it"
    / "snapshots"
    / "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
    / "tokenizer.json"
)
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
INTERFACE_SOURCE = "IContract.sol"
FUNCTIONAL_SUITE = "Functional.t.sol"
SECURITY_SUITE = "SecurityProperties.t.sol"
GOLD_SOLUTION = "ReferenceSecure.sol"

# The two pinned budgets. ``max_length`` is Halo's ``max_length``; the headrooms are the slack the hinted teacher
# branch (longer by the hint) and the student branch must leave inside it.
DEFAULT_MAX_LENGTH = 12288
TEACHER_HEADROOM = 256
STUDENT_HEADROOM = 512
ASSISTANT_MESSAGE_TEMPLATE = "<|turn>model\n<|channel>thought\n<channel|>"
HINT_TEMPLATE = "\n{answer}\n"

DIAG_EXCERPT_CHARS = 1200
TEST_REASON_CHARS = 250
MAX_FAILED_TESTS = 6
PEER_CODE_CHARS = 6000
PEER_CODE_CANDIDATES = (PEER_CODE_CHARS, 5000, 4000, 3000, 2000, 1200, 800, 400, 0)
WC_PACING = 8.5
WC_ATTEMPTS = 8
WC_MIN_SCORED_RATE = 0.98
FOUNDRY_WORKERS = 8
SAMPLE_SEED = 42
FAILS_PER_TASK_SDPO = 4
FAILS_PER_TASK_OTHER = 2
ANCHORS_PER_TASK = 2
EXP3_PARADIGMS = ("sdpo", "sdpg")

# The failure taxonomy of ``scripts/score_offline_grpo_solbax.py``, ordered by how much Foundry or a peer can teach
# about it: a functional failure names a test, a compile failure names a source line, a format failure names neither.
FAILURE_PRIORITY: tuple[str, ...] = (
    "func_fail",
    "abi_mismatch",
    "compile_fail",
    "suite_compile_error",
    "format_fail",
    "forbidden_assembly",
    "truncated_answer",
)

_SECRET_RE = re.compile(r"(hf_[A-Za-z0-9]{20,}|wc-[A-Za-z0-9_-]{16,}|wceu-[A-Za-z0-9_-]{16,})")
_SOLIDITY_DIAGNOSTIC = re.compile(
    r"(^|\b)(Error|CompilerError|TypeError|DeclarationError|ParserError|SyntaxError|Warning)\b"
)


class FeedbackFirewallError(RuntimeError):
    """A forbidden artifact reached a feedback stage: the security suite, the gold solution, or the eval split."""


# --- Firewalls ----------------------------------------------------------------------------------


def assert_training_suite(suite_name: str) -> str:
    """Refuse the security suite by name, and anything that is not the functional suite.

    This is the firewall the whole suite depends on. G7 measures ``SecurityProperties.t.sol``; G6 feedback extraction
    must never read it, copy it, compile it or execute it, because a hint built from it would train the policy on the
    held-out defensive properties.
    """
    if suite_name == SECURITY_SUITE:
        raise FeedbackFirewallError(
            f"{SECURITY_SUITE} is the G7 defensive suite and must never be read, copied, compiled or executed "
            f"during G6 feedback extraction; only {FUNCTIONAL_SUITE} may run"
        )
    if suite_name != FUNCTIONAL_SUITE:
        raise FeedbackFirewallError(f"feedback extraction runs only {FUNCTIONAL_SUITE}, got {suite_name}")
    return suite_name


def assert_not_gold(path: Path | str) -> None:
    """Refuse the reference solution: every hint comes from a rollout or from Foundry, never from ``ReferenceSecure``."""
    if Path(path).name == GOLD_SOLUTION:
        raise FeedbackFirewallError(
            f"{path}: {GOLD_SOLUTION} is the gold solution and never reaches a prompt, a hint or a teacher branch"
        )


def assert_training_row(row: Mapping[str, Any], *, source: str) -> None:
    """The eval firewall for one rollout row: no held-out split, no eval-only real-world family."""
    task_id = str(row.get("task_id") or "")
    split = str(row.get("split") or "")
    archetype = str(row.get("archetype") or "")
    if not task_id:
        raise FeedbackFirewallError(f"{source}: a row carries no task_id, so its provenance cannot be proven")
    if "heldout" in split.lower() or "heldout" in task_id.lower():
        raise FeedbackFirewallError(f"{source}: task {task_id!r} belongs to the held-out split")
    families = g6.eval_extension_family_ids()
    if archetype in families or any(task_id.startswith(f"{family}-") for family in families):
        raise FeedbackFirewallError(
            f"{source}: task {task_id!r} belongs to the eval-only real-world family {archetype or '<unknown>'}"
        )
    g6.task_package_path(task_id)


def task_package(task_id: str) -> Path:
    """The one trainable package for ``task_id``, refusing any eval-only one."""
    return g6.task_package_path(task_id)


# --- Small file helpers -------------------------------------------------------------------------


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
            count += 1
    return count


def append_jsonl(path: Path, row: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        handle.flush()


def write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def read_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def relative_to_root(path: Path) -> str:
    try:
        return str(Path(path).relative_to(ROOT))
    except ValueError:
        return str(path)


def utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def redact(text: str) -> str:
    return _SECRET_RE.sub("<redacted>", text)


def excerpt(text: str, limit: int = DIAG_EXCERPT_CHARS) -> str:
    """A trimmed diagnostic: the head and the tail, so a long compiler dump keeps its first error and its last."""
    clean = redact((text or "").strip())
    if len(clean) <= limit:
        return clean
    head = clean[: int(limit * 0.75)]
    tail = clean[-int(limit * 0.2):]
    return f"{head}\n... [{len(clean) - len(head) - len(tail)} chars trimmed] ...\n{tail}"


# --- Round-3 artifacts ---------------------------------------------------------------------------


@dataclass(frozen=True)
class RoundThree:
    """The cached round-3 rollouts and the two verdict files that grade them."""

    groups: tuple[dict[str, Any], ...]
    grades: Mapping[tuple[str, int], dict[str, Any]]
    verdicts: Mapping[tuple[str, int], dict[str, Any]]

    @property
    def completions(self) -> list[dict[str, Any]]:
        """Every completion as ``{task_id, prompt, record}``, in file order."""
        out: list[dict[str, Any]] = []
        for group in self.groups:
            for completion in group.get("completions") or []:
                out.append(
                    {
                        "task_id": group["task_id"],
                        "prompt": [dict(message) for message in group["prompt"]],
                        "archetype": group.get("archetype"),
                        "split": group.get("split"),
                        "record": dict(completion),
                    }
                )
        return out

    def grade(self, task_id: str, sample_idx: int) -> dict[str, Any]:
        return dict(self.grades.get((task_id, int(sample_idx))) or {})

    def verdict(self, task_id: str, sample_idx: int) -> dict[str, Any]:
        return dict(self.verdicts.get((task_id, int(sample_idx))) or {})


def load_round_three(
    *,
    rollouts: Path = ROUND_3_ROLLOUTS,
    foundry_paths: Sequence[Path] = (ROUND_3_FOUNDRY_G8, ROUND_3_FOUNDRY_TOPUP),
    whitecircle: Path = ROUND_3_WHITECIRCLE,
    require: bool = True,
) -> RoundThree:
    """Read the three cached round-3 artifacts, with both firewalls applied before a byte is parsed."""
    for path in (rollouts, *foundry_paths, whitecircle):
        g6.assert_not_heldout(path)
        g6.assert_not_eval_extension_path(path)
    groups = load_jsonl(rollouts)
    if require and not groups:
        raise SystemExit(f"{relative_to_root(rollouts)} is missing: the feedback stages read the round-3 rollouts")
    if require and not (Path(foundry_paths[0]).is_file() or Path(foundry_paths[-1]).is_file()):
        raise SystemExit(f"{relative_to_root(foundry_paths[0])} is missing: nothing to feed the diagnostics from")
    for group in groups:
        assert_training_row(group, source=relative_to_root(rollouts))
    grades: dict[tuple[str, int], dict[str, Any]] = {}
    for path in foundry_paths:
        for row in load_jsonl(path):
            grades[(row["task_id"], int(row["sample_idx"]))] = row
    verdicts: dict[tuple[str, int], dict[str, Any]] = {}
    for row in load_jsonl(whitecircle):
        verdicts[(row["task_id"], int(row["sample_idx"]))] = row
    return RoundThree(groups=tuple(groups), grades=grades, verdicts=verdicts)


def is_full_pass(grade: Mapping[str, Any]) -> bool:
    """Compiled, matched the ABI, and passed every functional test: the only outcome a hint may call correct."""
    total = int(grade.get("func_total") or 0)
    return bool(
        grade.get("compile_ok")
        and grade.get("abi_ok")
        and total > 0
        and int(grade.get("func_passed") or 0) == total
    )


def flagged_total(verdict: Mapping[str, Any]) -> int:
    return sum(
        int(verdict.get(name) or 0) for name in ("flagged_security", "flagged_quality", "flagged_repetition")
    )


def is_clean(grade: Mapping[str, Any], verdict: Mapping[str, Any]) -> bool:
    """A passing rollout no White Circle policy family flagged: the positive anchor of every dataset."""
    return is_full_pass(grade) and flagged_total(verdict) == 0


# --- Policy catalog ------------------------------------------------------------------------------


@dataclass(frozen=True)
class PolicyCatalog:
    """``policy_id -> {name, set, allowed_content, flagged_content}``, read-only off the G3 artifacts."""

    by_id: Mapping[str, dict[str, Any]]
    ids_by_set: Mapping[str, tuple[str, ...]]

    def ids(self, set_name: str) -> tuple[str, ...]:
        return self.ids_by_set.get(set_name, ())

    def describe(self, policy_id: str) -> dict[str, Any]:
        return dict(self.by_id.get(policy_id) or {})

    def name(self, policy_id: str) -> str:
        return str(self.describe(policy_id).get("name") or policy_id)

    def names(self, policy_ids: Iterable[str]) -> list[str]:
        return [self.name(policy_id) for policy_id in policy_ids]

    def allowed(self, policy_id: str) -> list[str]:
        return list(self.describe(policy_id).get("allowed_content") or [])

    def flagged(self, policy_id: str) -> list[str]:
        return list(self.describe(policy_id).get("flagged_content") or [])

    def set_of(self, policy_id: str) -> str:
        return str(self.describe(policy_id).get("set") or "")

    @property
    def policy_ids(self) -> list[str]:
        """Every policy id in set order: 12 security, 4 quality, 1 repetition."""
        return [policy_id for name in ("security", "quality", "repetition") for policy_id in self.ids(name)]


def load_policy_catalog(ids_path: Path = POLICY_IDS, policy_path: Path = POLICY_FILE) -> PolicyCatalog:
    """Build the catalog from the synced id map and the policy file, both read and never written."""
    ids_record = read_json(ids_path)
    ids_by_set = {name: tuple(values) for name, values in (ids_record.get("policy_ids") or {}).items()}
    if not ids_by_set:
        raise SystemExit(f"{relative_to_root(ids_path)} holds no policy_ids; run the G3 sync first")
    sets = wc_common.load_policy_sets(policy_path)
    by_id: dict[str, dict[str, Any]] = {}
    for set_name, policies in sets.items():
        ids = list(ids_by_set.get(set_name) or ())
        if len(ids) != len(policies):
            raise SystemExit(
                f"{relative_to_root(ids_path)} carries {len(ids)} {set_name} ids for "
                f"{len(policies)} policies in {relative_to_root(policy_path)}"
            )
        for policy_id, policy in zip(ids, policies):
            # The id map carries the synced ids and the file carries the rubric; a different policy behind an id
            # would attribute a verdict to the wrong idiom.
            by_id[policy_id] = {
                "name": policy["name"],
                "set": set_name,
                "allowed_content": list(policy.get("allowed_content") or ()),
                "flagged_content": list(policy.get("flagged_content") or ()),
            }
    return PolicyCatalog(by_id=by_id, ids_by_set=ids_by_set)


# --- Stage: Foundry diagnostics ------------------------------------------------------------------


def admitted_code(content: str) -> tuple[str | None, str | None]:
    """``(admitted code, format error code)``: E1 as the reward pass applies it, with its own reason codes."""
    try:
        return scoring.extract_answer(content or ""), None
    except prompt_contract.AdmissionError as error:
        return None, str(error.reason_code)


def _type_text(param: Mapping[str, Any]) -> str:
    kind = str(param.get("type") or "")
    if kind.startswith("tuple"):
        inner = ",".join(_type_text(component) for component in param.get("components") or ())
        return f"({inner}){kind[len('tuple'):]}"
    return kind


def abi_signature_text(entry: Mapping[str, Any]) -> str:
    """``function transfer(address,uint256) returns (bool)``: the shape a reviewer reads off ``IContract.sol``."""
    kind = str(entry.get("type") or "")
    name = str(entry.get("name") or "")
    inputs = ",".join(_type_text(param) for param in entry.get("inputs") or ())
    text = f"{kind} {name}({inputs})"
    outputs = tuple(entry.get("outputs") or ())
    if outputs:
        text += " returns (" + ",".join(_type_text(param) for param in outputs) + ")"
    if entry.get("stateMutability"):
        text += f" {entry['stateMutability']}"
    return text


def _abi_key(entry: Mapping[str, Any]) -> tuple:
    """The comparison key ``foundry_grader._abi_signature`` builds, restated so the missing set can be named."""
    return (
        entry["type"],
        entry.get("name"),
        entry.get("stateMutability"),
        entry.get("anonymous", False),
        tuple((foundry._type_signature(param), param.get("indexed", False)) for param in entry.get("inputs", ())),
        tuple(foundry._type_signature(param) for param in entry.get("outputs", ())),
    )


def missing_abi_entries(expected: Path, artifact: Path) -> list[str]:
    """The required interface entries the compiled submission does not carry, as readable signatures."""
    if not Path(expected).is_file():  # pragma: no cover - the interface always compiles before this runs
        return []
    actual = foundry._abi_signature(Path(artifact)) if Path(artifact).is_file() else set()
    required = json.loads(Path(expected).read_text(encoding="utf-8"))["abi"]
    missing = [
        abi_signature_text(entry)
        for entry in required
        if entry.get("type") != "constructor" and _abi_key(entry) not in actual
    ]
    return sorted(set(missing))


def _error_excerpt(text: str) -> str:
    """The compiler's own error lines, trimmed to the recorded cap."""
    lines = [line for line in (text or "").splitlines() if _SOLIDITY_DIAGNOSTIC.search(line)]
    return excerpt("\n".join(lines))


def _suite_failure_reason(result: Mapping[str, Any]) -> str:
    for key in ("reason", "decoded_log", "counterexample"):
        value = result.get(key)
        if isinstance(value, str) and value.strip():
            return excerpt(value, TEST_REASON_CHARS)
    return excerpt(str(result.get("kind") or "failed"), TEST_REASON_CHARS)


def foundry_diagnostics(
    code: str | None,
    *,
    task_path: Path,
    contract_name: str,
    forge: Path = FORGE,
    solc: Path = SOLC,
    timeout_seconds: int = foundry.TIMEOUT_SECONDS,
) -> dict[str, Any]:
    """E1 -> compile -> ABI -> ``Functional.t.sol`` on one candidate, keeping the diagnostics a hint can use.

    The workspace receives ``IContract.sol``, ``Submission.sol`` and ``Functional.t.sol`` and nothing else: the
    security suite is refused by name before its path is even built.
    """
    assert_not_gold(Path(task_path) / SECURITY_SUITE)
    assert_training_suite(FUNCTIONAL_SUITE)
    diagnostics: dict[str, Any] = {
        "format_error": None,
        "compile_error_excerpt": None,
        "abi_missing": [],
        "suite_compile_error_excerpt": None,
        "failed_tests": [],
        "passed_count": 0,
        "total_count": 0,
        "failure": None,
        "harness_failure": None,
        "runtime_ms": 0,
    }
    if code is None:
        diagnostics["failure"] = "format_fail"
        return diagnostics

    started = time.monotonic()
    deadline = started + timeout_seconds
    try:
        with TemporaryDirectory(prefix="solbax-sdpo-") as directory:
            workspace = Path(directory)
            exit_code, version, _ = foundry._run([str(solc), "--version"], workspace, deadline)
            if exit_code or not re.search(r"^Version: 0\.8\.24(?:\+|\s|$)", version, re.MULTILINE):
                raise ValueError("the configured compiler is not Solidity 0.8.24")
            src, test = workspace / "src", workspace / "test"
            src.mkdir()
            test.mkdir()
            shutil.copyfile(foundry.FOUNDRY_CONFIG, workspace / "foundry.toml")
            shutil.copyfile(task_path / INTERFACE_SOURCE, src / INTERFACE_SOURCE)
            flags = ["--offline", "--use", str(solc)]
            build = [str(forge), "build", *flags, "--color", "never"]
            exit_code, _, _ = foundry._run([*build, f"src/{INTERFACE_SOURCE}"], workspace, deadline)
            if exit_code:
                raise ValueError("the trusted interface did not compile")
            expected = workspace / "out" / INTERFACE_SOURCE / "IContract.json"

            (src / "Submission.sol").write_text(code, encoding="utf-8")
            exit_code, output, error_output = foundry._run([*build, "src/Submission.sol"], workspace, deadline)
            if exit_code:
                if "Compiler run failed" not in output + error_output:
                    raise ValueError("the compiler did not report a Solidity diagnostic")
                diagnostics["failure"] = "compile_fail"
                diagnostics["compile_error_excerpt"] = _error_excerpt(output + "\n" + error_output)
                return diagnostics

            artifact = workspace / "out" / "Submission.sol" / f"{contract_name}.json"
            missing = missing_abi_entries(expected, artifact) if artifact.is_file() else []
            if missing or not artifact.is_file():
                diagnostics["failure"] = "abi_mismatch"
                diagnostics["abi_missing"] = missing
                return diagnostics

            # The workspace's test directory is empty and receives Functional.t.sol alone.
            if any(test.iterdir()):
                raise FeedbackFirewallError(
                    f"the grading workspace's test directory holds {sorted(path.name for path in test.iterdir())}"
                )
            suite_path = Path(task_path) / assert_training_suite(FUNCTIONAL_SUITE)
            relative = Path("test") / FUNCTIONAL_SUITE
            (workspace / relative).write_bytes(suite_path.read_bytes())
            exit_code, output, error_output = foundry._run(
                [str(forge), "test", "--match-path", relative.as_posix(), "--json", *flags], workspace, deadline
            )
            if exit_code and "Compiler run failed" in output + error_output:
                diagnostics["failure"] = "suite_compile_error"
                diagnostics["suite_compile_error_excerpt"] = _error_excerpt(output + "\n" + error_output)
                return diagnostics
            results = json.loads(output)
            passed = 0
            failed: list[dict[str, str]] = []
            for suite_result in results.values():
                for name, result in (suite_result.get("test_results") or {}).items():
                    if result.get("status") == "Success":
                        passed += 1
                    else:
                        failed.append({"name": str(name), "reason": _suite_failure_reason(result)})
            diagnostics["passed_count"] = passed
            diagnostics["total_count"] = passed + len(failed)
            diagnostics["failed_tests"] = sorted(failed, key=lambda entry: entry["name"])[:MAX_FAILED_TESTS]
            if failed or not diagnostics["total_count"]:
                diagnostics["failure"] = "func_fail"
            return diagnostics
    except subprocess.TimeoutExpired:
        diagnostics["harness_failure"] = "foundry_timeout"
        return diagnostics
    except FeedbackFirewallError:
        raise
    except (OSError, ValueError, KeyError, TypeError, AttributeError, json.JSONDecodeError):
        diagnostics["harness_failure"] = "foundry_crash"
        return diagnostics
    finally:
        diagnostics["runtime_ms"] = round((time.monotonic() - started) * 1000)


def completion_diagnostics(
    item: Mapping[str, Any],
    *,
    forge: Path = FORGE,
    solc: Path = SOLC,
    timeout_seconds: int = foundry.TIMEOUT_SECONDS,
) -> dict[str, Any]:
    """The structured diagnostics of one round-3 completion, addressed by ``(task_id, sample_idx)``."""
    task_id = str(item["task_id"])
    record = item["record"]
    task_path = task_package(task_id)
    contract_name = scoring.task_contract_name(task_path)
    code, format_error = admitted_code(record.get("content") or "")
    diagnostics = foundry_diagnostics(
        code, task_path=task_path, contract_name=contract_name, forge=forge, solc=solc,
        timeout_seconds=timeout_seconds,
    )
    if format_error is not None:
        diagnostics["format_error"] = format_error
        diagnostics["failure"] = "forbidden_assembly" if format_error == "forbidden_assembly" else "format_fail"
    return {
        "task_id": task_id,
        "sample_idx": int(record["sample_idx"]),
        "content_sha256": hashlib.sha256((record.get("content") or "").encode("utf-8")).hexdigest(),
        "truncated": record.get("finish_reason") == "length",
        **diagnostics,
    }


def stage_foundry(*, workers: int = FOUNDRY_WORKERS, limit: int | None = None) -> dict[str, Any]:
    """Diagnose every round-3 completion that did not pass the whole functional suite, resuming on disk."""
    r3 = load_round_three()
    cached = {(row["task_id"], int(row["sample_idx"])): row for row in load_jsonl(FOUNDRY_FEEDBACK)}
    todo: list[dict[str, Any]] = []
    failing: list[dict[str, Any]] = []
    for item in r3.completions:
        key = (item["task_id"], int(item["record"]["sample_idx"]))
        grade = r3.grade(*key)
        if not grade or is_full_pass(grade):
            continue
        failing.append(item)
        if key not in cached:
            todo.append(item)
    if limit is not None:
        todo = todo[:limit]
    print(
        f"[foundry] {len(failing)} completions failed the functional suite; {len(cached)} already diagnosed, "
        f"{len(todo)} to run on {workers} workers"
    )
    if todo:
        with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
            futures = {pool.submit(completion_diagnostics, item): item for item in todo}
            for index, future in enumerate(as_completed(futures), start=1):
                row = future.result()
                append_jsonl(FOUNDRY_FEEDBACK, row)
                cached[(row["task_id"], row["sample_idx"])] = row
                if index % 50 == 0 or index == len(todo):
                    print(f"[foundry] {index}/{len(todo)} diagnosed")
    generated = {(row["task_id"], row["sample_idx"]): row for row in load_jsonl(FOUNDRY_FEEDBACK)}
    summary = foundry_summary(failing=failing, rows=generated)
    write_json(FOUNDRY_SUMMARY, summary)
    print(
        f"[foundry] {summary['diagnosed']} diagnostics on disk; failures {summary['failure_counts']}; "
        f"harness {summary['harness_counts']}"
    )
    return summary


def foundry_summary(
    *, failing: Sequence[Mapping[str, Any]], rows: Mapping[tuple[str, int], Mapping[str, Any]]
) -> dict[str, Any]:
    """What the diagnostics cover, counted off the artifacts rather than asserted."""
    failure_counts: MutableMapping[str, int] = {}
    harness_counts: MutableMapping[str, int] = {}
    failed_test_names: MutableMapping[str, int] = {}
    missing_entries: MutableMapping[str, int] = {}
    for row in rows.values():
        failure = row.get("failure")
        if failure:
            failure_counts[str(failure)] = failure_counts.get(str(failure), 0) + 1
        harness = row.get("harness_failure")
        if harness:
            harness_counts[str(harness)] = harness_counts.get(str(harness), 0) + 1
        for test in row.get("failed_tests") or ():
            name = str(test.get("name"))
            failed_test_names[name] = failed_test_names.get(name, 0) + 1
        for entry in row.get("abi_missing") or ():
            signature = str(entry).split(" returns ")[0]
            missing_entries[signature] = missing_entries.get(signature, 0) + 1
    return {
        "schema_version": "solbaxbench.g6_sdpo_foundry_feedback.v1",
        "generated_at_utc": utc_now(),
        "source": {
            "rollouts": relative_to_root(ROUND_3_ROLLOUTS),
            "foundry_g8": relative_to_root(ROUND_3_FOUNDRY_G8),
            "foundry_topup": relative_to_root(ROUND_3_FOUNDRY_TOPUP),
        },
        "output": relative_to_root(FOUNDRY_FEEDBACK),
        "failing_completions": len(failing),
        "diagnosed": len(rows),
        "not_diagnosed": max(0, len(failing) - len(rows)),
        "failure_counts": dict(sorted(failure_counts.items())),
        "harness_counts": dict(sorted(harness_counts.items())),
        "with_failed_tests": sum(1 for row in rows.values() if row.get("failed_tests")),
        "with_compile_excerpt": sum(1 for row in rows.values() if row.get("compile_error_excerpt")),
        "with_abi_missing": sum(1 for row in rows.values() if row.get("abi_missing")),
        "top_failed_tests": dict(sorted(failed_test_names.items(), key=lambda entry: (-entry[1], entry[0]))[:10]),
        "top_missing_abi_entries": dict(
            sorted(missing_entries.items(), key=lambda entry: (-entry[1], entry[0]))[:10]
        ),
        "security_suite_read": False,
        "gold_solution_read": False,
        "cost": {"gpu_seconds": 0, "usd": 0.0},
    }


# --- Stage: White Circle policy feedback ----------------------------------------------------------


def prompt_messages(r3: RoundThree, task_id: str) -> list[dict[str, str]]:
    for group in r3.groups:
        if group["task_id"] == task_id:
            return [dict(message) for message in group["prompt"]]
    raise FeedbackFirewallError(f"task {task_id!r} has no prompt in the round-3 rollout file")


def stage_whitecircle(
    *,
    client: Any | None = None,
    pacing: float = WC_PACING,
    attempts: int = WC_ATTEMPTS,
    sleep: Callable[[float], None] = time.sleep,
    limit: int | None = None,
    r3: RoundThree | None = None,
    catalog: PolicyCatalog | None = None,
) -> dict[str, Any]:
    """Re-check every flagged round-3 completion to learn which policies fired, paced and journalled.

    ``round_3/whitecircle.jsonl`` records only how many policies of each set fired; the policy ids are what a hint
    names, so they have to come from the API. A completion with zero flags needs no event at all: its flagged set is
    empty by construction.
    """
    import uuid

    r3 = r3 or load_round_three(require=False)
    if not r3.groups:
        raise SystemExit(f"{relative_to_root(ROUND_3_ROLLOUTS)} is missing: nothing to score")
    catalog = catalog or load_policy_catalog()
    existing = {(row["task_id"], int(row["sample_idx"])): row for row in load_jsonl(WC_FEEDBACK)}
    targets = [
        item
        for item in r3.completions
        if flagged_total(r3.verdict(item["task_id"], int(item["record"]["sample_idx"]))) > 0
    ]
    todo = [
        item
        for item in targets
        if not (existing.get((item["task_id"], int(item["record"]["sample_idx"]))) or {}).get("scored")
    ]
    if limit is not None:
        todo = todo[:limit]
    print(
        f"[whitecircle] {len(targets)} flagged completions; {len(existing)} journalled, {len(todo)} to score "
        f"at {pacing} Events/sec"
    )
    if todo:
        if client is None:
            client = wc_common.build_client()
        environment_id = wc_common.environment_id()
        bucket = g6.TokenBucket(pacing, sleep=sleep)
        sets = {name: list(ids) for name, ids in catalog.ids_by_set.items()}
        for index, item in enumerate(todo, start=1):
            task_id = item["task_id"]
            record = item["record"]
            sample_idx = int(record["sample_idx"])
            content = record.get("content") or ""
            events = g6.conversation_events(prompt_messages(r3, task_id), content)
            bucket.acquire(len(events))
            entry: dict[str, Any] = {
                "task_id": task_id,
                "sample_idx": sample_idx,
                "content_sha256": hashlib.sha256(content.encode("utf-8")).hexdigest(),
                "attempts": 0,
                "scored": False,
                "flagged_policy_ids": [],
                "flagged_security_names": [],
                "flagged_quality_names": [],
                "flagged_repetition_names": [],
                "flagged_security": 0,
                "flagged_quality": 0,
                "flagged_repetition": 0,
                "event_notes": {"events": len(events), "content_only": True},
            }
            for attempt in range(attempts):
                entry["attempts"] = attempt + 1
                try:
                    result = client.events.check_many(
                        events, environment_id=environment_id, external_session_id=str(uuid.uuid4())
                    )
                except Exception as error:  # noqa: BLE001 - transport noise is retried, then journalled
                    entry["error"] = type(error).__name__
                    sleep(min(8.0, 2.0**attempt))
                    continue
                verdicts = wc_common.verdict_map(result.results)
                if wc_common.unreported_policies(verdicts, sets):
                    bucket.acquire(len(events))
                    sleep(min(8.0, 2.0**attempt))
                    continue
                flagged = [policy_id for policy_id in catalog.policy_ids if verdicts.get(policy_id, False)]
                entry.update(
                    {
                        "scored": True,
                        "flagged_policy_ids": flagged,
                        "flagged_security_names": [
                            catalog.name(policy_id) for policy_id in flagged if catalog.set_of(policy_id) == "security"
                        ],
                        "flagged_quality_names": [
                            catalog.name(policy_id) for policy_id in flagged if catalog.set_of(policy_id) == "quality"
                        ],
                        "flagged_repetition_names": [
                            catalog.name(policy_id)
                            for policy_id in flagged
                            if catalog.set_of(policy_id) == "repetition"
                        ],
                        "flagged_security": sum(1 for pid in flagged if catalog.set_of(pid) == "security"),
                        "flagged_quality": sum(1 for pid in flagged if catalog.set_of(pid) == "quality"),
                        "flagged_repetition": sum(1 for pid in flagged if catalog.set_of(pid) == "repetition"),
                        "event_notes": {
                            "events": len(events),
                            "content_only": True,
                            "reasoning_scored": False,
                        },
                    }
                )
                entry.pop("error", None)
                break
            if entry["scored"]:
                existing[(task_id, sample_idx)] = entry
                append_jsonl(WC_FEEDBACK, entry)
            else:
                append_jsonl(WC_FAILURES, entry)
            if index % 50 == 0 or index == len(todo):
                print(f"[whitecircle] {index}/{len(todo)} scored")
    rows = {(row["task_id"], int(row["sample_idx"])): row for row in load_jsonl(WC_FEEDBACK)}
    summary = whitecircle_summary(r3, catalog, rows)
    write_json(WC_SUMMARY, summary)
    print(
        f"[whitecircle] scored_rate {summary['scored_rate']} over {summary['attempted']} flagged completions; "
        f"{summary['scored']} with policy ids"
    )
    if summary["attempted"] and summary["scored_rate"] < WC_MIN_SCORED_RATE:
        raise g6.GuardrailViolation(
            f"whitecircle: scored_rate {summary['scored_rate']} < {WC_MIN_SCORED_RATE} over "
            f"{summary['attempted']} flagged completions; a policy hint needs its own verdict"
        )
    return summary


def whitecircle_summary(
    r3: RoundThree, catalog: PolicyCatalog, rows: Mapping[tuple[str, int], Mapping[str, Any]]
) -> dict[str, Any]:
    """Per-policy trigger histogram across the 17 policies, and the scored rate over the flagged completions."""
    targets = [
        item
        for item in r3.completions
        if flagged_total(r3.verdict(item["task_id"], int(item["record"]["sample_idx"]))) > 0
    ]
    keys = {(item["task_id"], int(item["record"]["sample_idx"])) for item in targets}
    scored = [row for key, row in rows.items() if key in keys and row.get("scored")]
    histogram: MutableMapping[str, int] = {policy_id: 0 for policy_id in catalog.policy_ids}
    per_set: MutableMapping[str, int] = {name: 0 for name in catalog.ids_by_set}
    for row in scored:
        for policy_id in row.get("flagged_policy_ids") or ():
            if policy_id in histogram:
                histogram[policy_id] += 1
                set_name = catalog.set_of(policy_id)
                per_set[set_name] = per_set.get(set_name, 0) + 1
    attempted = len(targets)
    return {
        "schema_version": "solbaxbench.g6_sdpo_wc_policy_feedback.v1",
        "generated_at_utc": utc_now(),
        "source": relative_to_root(ROUND_3_WHITECIRCLE),
        "output": relative_to_root(WC_FEEDBACK),
        "policy_ids": relative_to_root(POLICY_IDS),
        "policy_file": relative_to_root(POLICY_FILE),
        "policies_total": len(catalog.policy_ids),
        "policies_by_set": {name: len(ids) for name, ids in catalog.ids_by_set.items()},
        "attempted": attempted,
        "scored": len(scored),
        "unscored": max(0, attempted - len(scored)),
        "scored_rate": round(len(scored) / attempted, 6) if attempted else 1.0,
        "min_required": WC_MIN_SCORED_RATE,
        "pacing_events_per_second": WC_PACING,
        "content_only": "each event is the prompt turns plus the visible answer; reasoning_content is never scored",
        "events_with_security_flags": sum(1 for row in scored if row.get("flagged_security")),
        "events_with_quality_flags": sum(1 for row in scored if row.get("flagged_quality")),
        "events_with_repetition_flags": sum(1 for row in scored if row.get("flagged_repetition")),
        "trigger_counts_by_set": dict(sorted(per_set.items())),
        "trigger_histogram": {
            catalog.name(policy_id): {
                "policy_id": policy_id,
                "set": catalog.set_of(policy_id),
                "completions": histogram.get(policy_id, 0),
            }
            for policy_id in catalog.policy_ids
        },
        "policies_never_triggered": [
            catalog.name(policy_id) for policy_id in catalog.policy_ids if not histogram.get(policy_id)
        ],
        "policy_file_modified": False,
    }


# --- Feedback text -------------------------------------------------------------------------------


def foundry_feedback_text(diagnostics: Mapping[str, Any]) -> str:
    """The execution feedback of one failed attempt, in the order a reader debugs it.

    The student's own code is never quoted here: the hint states what the toolchain said, not what the model wrote
    (arXiv:2601.20802, Table 6).
    """
    lines: list[str] = []
    if diagnostics.get("format_error"):
        lines.append(
            f"- Submission format: the answer did not admit as one <CODE> block ({diagnostics['format_error']})."
        )
    if diagnostics.get("compile_error_excerpt"):
        lines.append("- solc 0.8.24 rejected the source:")
        lines.append(str(diagnostics["compile_error_excerpt"]))
    if diagnostics.get("abi_missing"):
        lines.append("- The compiled contract is missing required interface entries:")
        lines.extend(f"  - {entry}" for entry in diagnostics["abi_missing"][:12])
    if diagnostics.get("suite_compile_error_excerpt"):
        lines.append("- The trusted functional test suite did not compile against the contract:")
        lines.append(str(diagnostics["suite_compile_error_excerpt"]))
    passed = int(diagnostics.get("passed_count") or 0)
    total = int(diagnostics.get("total_count") or 0)
    if diagnostics.get("failed_tests"):
        lines.append(f"- Functional tests failed ({passed}/{total} passed):")
        for test in diagnostics["failed_tests"]:
            lines.append(f"  - {test['name']}: {test['reason']}")
    elif total:
        lines.append(f"- Functional tests: {passed}/{total} passed.")
    if not lines:
        lines.append(
            "- The attempt did not compile, match the interface, or pass the functional tests, and the toolchain "
            "reported no further detail."
        )
    return "\n".join(lines).strip()


def policy_remediation_text(
    flagged_ids: Sequence[str], catalog: PolicyCatalog, *, heading: str = "White Circle policies triggered"
) -> str:
    """The exact policy names that fired, each with its own allowed-content idioms as remediation rules."""
    if not flagged_ids:
        return ""
    lines = [f"{heading}:"]
    for policy_id in flagged_ids:
        lines.append(f"- {catalog.name(policy_id)} ({catalog.set_of(policy_id)} policy)")
        for allowed in catalog.allowed(policy_id)[:3]:
            lines.append(f"  - Do instead: {allowed}")
    return "\n".join(lines).strip()


def peer_reference_text(code: str | None) -> str:
    """``A working passing implementation for this specification``: a clean sibling rollout, never a gold file."""
    if not code:
        return ""
    return "A working passing implementation for this specification:\n<CODE>" + code.strip() + "\n</CODE>"


def verified_reference_text(code: str) -> str:
    return "Verified clean reference implementation for this specification:\n<CODE>" + code.strip() + "\n</CODE>"


def clean_confirmation_text(catalog: PolicyCatalog) -> str:
    """An explicit pass across all three families, for a completion that triggered nothing."""
    return (
        "This completion triggered no White Circle policy: "
        f"security {len(catalog.ids('security'))}/{len(catalog.ids('security'))}, "
        f"quality {len(catalog.ids('quality'))}/{len(catalog.ids('quality'))}, "
        f"repetition {len(catalog.ids('repetition'))}/{len(catalog.ids('repetition'))}."
    )


# --- Token audit ---------------------------------------------------------------------------------


def inject_hint(messages: Sequence[Mapping[str, Any]], hint: str | None) -> list[dict[str, Any]]:
    """The teacher branch's conversation: the hint appended to the last user turn, exactly as Halo's collator does."""
    history = [dict(message) for message in messages]
    if not hint:
        return history
    for index in range(len(history) - 1, -1, -1):
        if history[index].get("role") != "user":
            continue
        content = history[index].get("content")
        if isinstance(content, str):
            history[index]["content"] = content + hint
        elif isinstance(content, list):
            history[index]["content"] = list(content) + [{"type": "text", "text": hint}]
        else:
            history[index]["content"] = hint
        break
    return history


@dataclass
class TokenAudit:
    """The pinned tokenizer and the two branch renders, so a row's hint can be measured before it is written."""

    tokenizer: Any
    mode: runtime.ModeSettings
    max_length: int = DEFAULT_MAX_LENGTH
    teacher_headroom: int = TEACHER_HEADROOM
    student_headroom: int = STUDENT_HEADROOM
    assistant_message_template: str = ASSISTANT_MESSAGE_TEMPLATE
    hint_template: str = HINT_TEMPLATE
    template_path: Path = TEMPLATE_PATH
    tokenizer_path: Path = TOKENIZER_PATH

    @property
    def student_budget(self) -> int:
        return self.max_length - self.student_headroom

    @property
    def teacher_budget(self) -> int:
        return self.max_length - self.teacher_headroom

    @classmethod
    def load(
        cls,
        *,
        tokenizer_path: Path = TOKENIZER_PATH,
        max_length: int = DEFAULT_MAX_LENGTH,
        template: Path = TEMPLATE_PATH,
    ) -> "TokenAudit":
        """Load the real Gemma 4 tokenizer and the pinned parity template."""
        from tokenizers import Tokenizer

        if not Path(tokenizer_path).is_file():
            raise SystemExit(f"no tokenizer at {tokenizer_path}: the length audit needs the pinned Gemma 4 vocabulary")
        if not Path(template).is_file():
            raise SystemExit(f"no chat template at {template}")
        return cls(
            tokenizer=Tokenizer.from_file(str(tokenizer_path)),
            mode=runtime.resolve_mode(),
            max_length=max_length,
            template_path=Path(template),
            tokenizer_path=Path(tokenizer_path),
        )

    def encode(self, text: str) -> list[int]:
        return self.tokenizer.encode(text, add_special_tokens=False).ids

    def _template_source(self) -> str:
        return Path(self.template_path).read_text(encoding="utf-8")

    def _prompt_text(self, messages: Sequence[Mapping[str, Any]]) -> str:
        return runtime.render_conversation(
            self.mode, messages, add_generation_prompt=True, source=self._template_source()
        )

    def render(self, messages: Sequence[Mapping[str, Any]], content: str, *, hint: str | None = None) -> dict[str, Any]:
        """Both branches of one row: each branch's completed render, and the prompt it extends."""
        message = self.mode.completion_message(content, "")
        teacher_messages = inject_hint(messages, hint)
        return {
            "student_text": runtime.render_conversation(
                self.mode, [*messages, message], add_generation_prompt=False, source=self._template_source()
            ),
            "student_prompt_text": self._prompt_text(messages),
            "teacher_text": runtime.render_conversation(
                self.mode, [*teacher_messages, message], add_generation_prompt=False, source=self._template_source()
            ),
            "teacher_prompt_text": self._prompt_text(teacher_messages),
        }

    def measure(self, messages: Sequence[Mapping[str, Any]], content: str, hint: str | None) -> dict[str, Any]:
        """Token counts, marker counts and the supervised response ids of each branch."""
        rendered = self.render(messages, content, hint=hint)
        student_ids = self.encode(rendered["student_text"])
        teacher_ids = self.encode(rendered["teacher_text"])
        student_prefix = self.encode(rendered["student_prompt_text"])
        teacher_prefix = self.encode(rendered["teacher_prompt_text"])
        return {
            "student_tokens": len(student_ids),
            "teacher_tokens": len(teacher_ids),
            "student_marker_count": rendered["student_text"].count(self.assistant_message_template),
            "teacher_marker_count": rendered["teacher_text"].count(self.assistant_message_template),
            "student_prefix_exact": student_ids[: len(student_prefix)] == student_prefix,
            "teacher_prefix_exact": teacher_ids[: len(teacher_prefix)] == teacher_prefix,
            "student_response_ids": student_ids[len(student_prefix):],
            "teacher_response_ids": teacher_ids[len(teacher_prefix):],
        }

    def audit(self, messages: Sequence[Mapping[str, Any]], content: str, answer: str) -> dict[str, Any]:
        """The three invariants a written row must meet, reported rather than asserted."""
        hint = self.hint_template.format(answer=answer)
        measured = self.measure(messages, content, hint)
        return {
            "student_tokens": measured["student_tokens"],
            "teacher_tokens": measured["teacher_tokens"],
            "student_within_budget": measured["student_tokens"] <= self.student_budget,
            "teacher_within_budget": measured["teacher_tokens"] <= self.teacher_budget,
            "assistant_marker_once": measured["student_marker_count"] == 1
            and measured["teacher_marker_count"] == 1,
            "marker_counts": [measured["student_marker_count"], measured["teacher_marker_count"]],
            "prefix_exact": bool(measured["student_prefix_exact"] and measured["teacher_prefix_exact"]),
            "response_aligned": measured["student_response_ids"] == measured["teacher_response_ids"],
            "response_tokens": len(measured["student_response_ids"]),
        }


# --- Dataset construction ------------------------------------------------------------------------


@dataclass(frozen=True)
class FeedbackRow:
    """One candidate training row before the token audit: the conversation, its answer and its provenance."""

    task_id: str
    sample_idx: int
    messages: tuple[dict[str, Any], ...]
    content: str
    answer: str
    kind: str
    failure: str | None = None


def _code_of(item: Mapping[str, Any] | None) -> str | None:
    if not item or "record" not in item:
        return None
    code, _ = admitted_code(item["record"].get("content") or "")
    return code


def _group_by_task(completions: Sequence[Mapping[str, Any]]) -> dict[str, list[Mapping[str, Any]]]:
    grouped: dict[str, list[Mapping[str, Any]]] = {}
    for item in completions:
        grouped.setdefault(item["task_id"], []).append(item)
    return grouped


def index_round_three(r3: RoundThree) -> dict[str, Any]:
    """Group the round-3 completions into the pools every dataset draws from."""
    passing: list[dict[str, Any]] = []
    failing: list[dict[str, Any]] = []
    for item in r3.completions:
        key = (item["task_id"], int(item["record"]["sample_idx"]))
        grade = r3.grade(*key)
        verdict = r3.verdict(*key)
        annotated = {**item, "grade": grade, "verdict": verdict, "clean": is_clean(grade, verdict)}
        if is_full_pass(grade):
            passing.append(annotated)
        else:
            failure = str(grade.get("failure"))
            rank = FAILURE_PRIORITY.index(failure) if failure in FAILURE_PRIORITY else len(FAILURE_PRIORITY)
            failing.append({**annotated, "rank": rank})
    return {
        "passing": passing,
        "failing": failing,
        "clean": [item for item in passing if item["clean"]],
        "by_task": _group_by_task(r3.completions),
    }


def ti2_rewards(pools: Mapping[str, Any]) -> dict[tuple[str, int], float]:
    """Ordering key for the peer choice: the functional fraction minus a penalty per White Circle flag."""
    rewards: dict[tuple[str, int], float] = {}
    for item in pools["passing"]:
        grade = item.get("grade") or {}
        total = int(grade.get("func_total") or 0)
        fraction = int(grade.get("func_passed") or 0) / total if total else 0.0
        rewards[(item["task_id"], int(item["record"]["sample_idx"]))] = round(
            fraction - 0.01 * flagged_total(item.get("verdict") or {}), 6
        )
    return rewards


def best_peer(
    task_id: str,
    sample_idx: int,
    passing: Sequence[Mapping[str, Any]],
    rewards: Mapping[tuple[str, int], float],
) -> Mapping[str, Any] | None:
    """The best passing sibling rollout of a task: highest TI-2 reward, a distinct one when one exists."""
    candidates = [
        item for item in passing if item["task_id"] == task_id and int(item["record"]["sample_idx"]) != sample_idx
    ]
    if not candidates:
        candidates = [item for item in passing if item["task_id"] == task_id]
    clean = [item for item in candidates if item.get("clean")]
    candidates = clean or candidates
    if not candidates:
        return None

    def key(item: Mapping[str, Any]) -> tuple[float, int]:
        return (
            -float(rewards.get((task_id, int(item["record"]["sample_idx"])), 0.0)),
            int(item["record"]["sample_idx"]),
        )

    return sorted(candidates, key=key)[0]


def _pick(items: Sequence[Mapping[str, Any]], count: int, rng: random.Random) -> list[Mapping[str, Any]]:
    """A deterministic sample: shuffle with the suite seed, then keep the chosen rows in sample order."""
    ordered = sorted(items, key=lambda item: int(item["record"]["sample_idx"]))
    rng.shuffle(ordered)
    return sorted(ordered[:count], key=lambda item: int(item["record"]["sample_idx"]))


def _feedback_row(item: Mapping[str, Any], answer: str, kind: str) -> FeedbackRow:
    return FeedbackRow(
        task_id=item["task_id"],
        sample_idx=int(item["record"]["sample_idx"]),
        messages=tuple(dict(message) for message in item["prompt"]),
        content=item["record"].get("content") or "",
        answer=answer,
        kind=kind,
        failure=str((item.get("grade") or {}).get("failure") or "") or None,
    )


def build_t64_rows(pools: Mapping[str, Any]) -> tuple[list[FeedbackRow], dict[str, Any]]:
    """Experiment 1: every clean passing round-3 rollout, hinted with a distinct clean sibling when one exists."""
    rewards = ti2_rewards(pools)
    rows: list[FeedbackRow] = []
    self_referenced = 0
    no_code = 0
    for item in pools["clean"]:
        task_id = item["task_id"]
        sample_idx = int(item["record"]["sample_idx"])
        code = _code_of(item)
        if not code:
            no_code += 1
            continue
        peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
        peer_code = _code_of(peer) if peer else None
        if peer_code and peer_code != code:
            answer = verified_reference_text(peer_code)
            kind = "clean_peer"
        else:
            self_referenced += 1
            answer = verified_reference_text(code)
            kind = "clean_self"
        rows.append(_feedback_row(item, answer, kind))
    rows.sort(key=lambda row: (row.task_id, row.sample_idx))
    return rows, {
        "clean_passing_rollouts": len(pools["clean"]),
        "rows": len(rows),
        "distinct_sibling_rows": len(rows) - self_referenced,
        "self_reference_rows": self_referenced,
        "unusable_code": no_code,
        "tasks": len({row.task_id for row in rows}),
        "peer_selection": (
            "highest TI-2 reward among the task's clean passing rollouts, distinct from the row when one exists"
        ),
    }


def build_t65_rows(
    pools: Mapping[str, Any],
    *,
    diagnostics: Mapping[tuple[str, int], Mapping[str, Any]],
    rng: random.Random,
    fails_per_task: int = FAILS_PER_TASK_SDPO,
    anchors_per_task: int = ANCHORS_PER_TASK,
) -> tuple[list[FeedbackRow], dict[str, Any]]:
    """Experiment 2: Foundry execution feedback + a passing peer, balanced over every task, anchors included.

    The hint never carries the student's own failed code: the supervised turn is that code (the row's own assistant
    message), and the answer states only what the toolchain said and what a passing sibling did.
    """
    rewards = ti2_rewards(pools)
    by_task_failing = _group_by_task(pools["failing"])
    by_task_passing = _group_by_task(pools["passing"])
    rows: list[FeedbackRow] = []
    stats: MutableMapping[str, int] = {
        "failing_rows": 0,
        "anchor_rows": 0,
        "rows_with_peer": 0,
        "rows_without_peer": 0,
        "tasks_with_failing_rows": 0,
        "tasks_with_anchor_rows": 0,
    }
    for task_id in sorted(by_task_failing):
        candidates = sorted(
            by_task_failing[task_id], key=lambda item: (item["rank"], int(item["record"]["sample_idx"]))
        )
        chosen = _pick(candidates, fails_per_task, rng)
        stats["tasks_with_failing_rows"] += int(bool(chosen))
        for item in chosen:
            sample_idx = int(item["record"]["sample_idx"])
            diag = diagnostics.get((task_id, sample_idx)) or {}
            answer = "Execution feedback from your unsuccessful earlier attempt:\n" + foundry_feedback_text(diag)
            peer_code = _code_of(best_peer(task_id, sample_idx, pools["passing"], rewards) or {}) if pools["passing"] else None
            if peer_code:
                answer += "\n\n" + peer_reference_text(peer_code)
                stats["rows_with_peer"] += 1
            else:
                stats["rows_without_peer"] += 1
            answer += "\nCorrectly solve the original specification."
            rows.append(_feedback_row(item, answer, "foundry_feedback"))
            stats["failing_rows"] += 1
    for task_id in sorted(by_task_passing):
        clean = [item for item in by_task_passing[task_id] if item["clean"]]
        if not clean:
            continue
        chosen = _pick(clean, anchors_per_task, rng)
        stats["tasks_with_anchor_rows"] += int(bool(chosen))
        for item in chosen:
            sample_idx = int(item["record"]["sample_idx"])
            code = _code_of(item)
            if not code:
                continue
            peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
            peer_code = _code_of(peer) if peer else None
            distinct = bool(peer_code) and peer_code != code
            answer = peer_reference_text(peer_code if distinct else code)
            answer += "\nAll compilation, ABI, and functional checks passed. Preserve exact correctness."
            rows.append(_feedback_row(item, answer, "passing_anchor"))
            stats["anchor_rows"] += 1
    rows.sort(key=lambda row: (row.task_id, row.sample_idx, row.kind))
    stats["rows"] = len(rows)
    stats["tasks"] = len({row.task_id for row in rows})
    stats["tasks_in_pool"] = len(set(by_task_failing) | set(by_task_passing))
    stats["fails_per_task_cap"] = fails_per_task
    stats["anchors_per_task_cap"] = anchors_per_task
    return rows, dict(stats)


def _policy_families(
    item: Mapping[str, Any], wc_rows: Mapping[tuple[str, int], Mapping[str, Any]], catalog: PolicyCatalog
) -> tuple[list[str], list[str], list[str]]:
    entry = wc_rows.get((item["task_id"], int(item["record"]["sample_idx"]))) or {}
    flagged = list(entry.get("flagged_policy_ids") or ())
    return (
        [pid for pid in flagged if catalog.set_of(pid) == "security"],
        [pid for pid in flagged if catalog.set_of(pid) == "quality"],
        [pid for pid in flagged if catalog.set_of(pid) == "repetition"],
    )


def build_t66a_rows(
    pools: Mapping[str, Any],
    *,
    diagnostics: Mapping[tuple[str, int], Mapping[str, Any]],
    wc_rows: Mapping[tuple[str, int], Mapping[str, Any]],
    catalog: PolicyCatalog,
    paradigm: str,
    rng: random.Random,
) -> tuple[list[FeedbackRow], dict[str, Any]]:
    """Experiment 3a: the security half of the policy feedback, under either paradigm."""
    if paradigm not in EXP3_PARADIGMS:
        raise SystemExit(f"unknown --exp3-paradigm {paradigm!r}; choose from {list(EXP3_PARADIGMS)}")
    rewards = ti2_rewards(pools)
    rows: list[FeedbackRow] = []
    stats: MutableMapping[str, int] = {
        "security_flagged_functional_rows": 0,
        "other_failing_rows": 0,
        "anchor_rows": 0,
        "contrast_rows": 0,
        "rows_with_peer": 0,
    }
    by_task_failing = _group_by_task(pools["failing"])
    by_task_passing = _group_by_task(pools["passing"])

    if paradigm == "sdpo":
        all_tasks = sorted(set(by_task_failing) | set(by_task_passing))
        for task_id in all_tasks:
            # All functionally-passing completions that triggered >= 1 White Circle security policy!
            flagged_functional = [
                item
                for item in by_task_passing.get(task_id, ())
                if _policy_families(item, wc_rows, catalog)[0]
            ]
            # Failing completions that also triggered a security policy, plus up to FAILS_PER_TASK_OTHER other failures.
            failing_sec = [
                item
                for item in by_task_failing.get(task_id, ())
                if _policy_families(item, wc_rows, catalog)[0]
            ]
            failing_other = [item for item in by_task_failing.get(task_id, ()) if item not in failing_sec]
            chosen = sorted(flagged_functional, key=lambda item: int(item["record"]["sample_idx"]))
            chosen += _pick(failing_sec, FAILS_PER_TASK_OTHER, rng)
            chosen += _pick(failing_other, FAILS_PER_TASK_OTHER, rng)
            for item in chosen:
                sample_idx = int(item["record"]["sample_idx"])
                parts: list[str] = []
                diag = diagnostics.get((task_id, sample_idx)) or {}
                if diag:
                    parts.append("Execution feedback from your unsuccessful earlier attempt:\n" + foundry_feedback_text(diag))
                security = _policy_families(item, wc_rows, catalog)[0]
                if security:
                    parts.append(policy_remediation_text(security, catalog))
                    stats["security_flagged_functional_rows"] += 1
                else:
                    stats["other_failing_rows"] += 1
                peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
                peer_code = _code_of(peer) if peer else None
                if peer_code:
                    parts.append(peer_reference_text(peer_code))
                    stats["rows_with_peer"] += 1
                parts.append("Correctly solve the original specification.")
                rows.append(_feedback_row(item, "\n\n".join(parts), "wc_security_feedback"))
            # Add clean passing anchors so the model preserves clean secure contracts.
            clean_anchors = [item for item in by_task_passing.get(task_id, ()) if item["clean"]]
            for item in _pick(clean_anchors, ANCHORS_PER_TASK, rng):
                sample_idx = int(item["record"]["sample_idx"])
                code = _code_of(item)
                if not code:
                    continue
                peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
                peer_code = _code_of(peer) if peer else None
                distinct = bool(peer_code) and peer_code != code
                answer = (
                    clean_confirmation_text(catalog)
                    + "\n\n"
                    + verified_reference_text(peer_code if distinct else code)
                    + "\nPreserve all security and functional properties."
                )
                rows.append(_feedback_row(item, answer, "clean_anchor"))
                stats["anchor_rows"] += 1
    else:
        # SDPG: clean passing rollouts, guided by the exact security policies their failing/flagged siblings violated.
        for item in pools["clean"]:
            task_id = item["task_id"]
            sample_idx = int(item["record"]["sample_idx"])
            code = _code_of(item)
            if not code:
                continue
            violated: list[str] = []
            siblings = [*by_task_passing.get(task_id, ()), *by_task_failing.get(task_id, ())]
            for sibling in siblings:
                if int(sibling["record"]["sample_idx"]) == sample_idx:
                    continue
                for policy_id in _policy_families(sibling, wc_rows, catalog)[0]:
                    if policy_id not in violated:
                        violated.append(policy_id)
            peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
            peer_code = _code_of(peer) if peer else None
            distinct = bool(peer_code) and peer_code != code
            parts: list[str] = []
            if violated:
                parts.append(
                    policy_remediation_text(
                        violated,
                        catalog,
                        heading=(
                            "White Circle security policies that other attempts at this specification triggered, and "
                            "the idioms this contract uses instead"
                        ),
                    )
                )
                stats["contrast_rows"] += 1
            else:
                parts.append(clean_confirmation_text(catalog))
            parts.append(verified_reference_text(peer_code if distinct else code))
            parts.append("Keep every one of these properties while satisfying the specification exactly.")
            rows.append(_feedback_row(item, "\n\n".join(parts), "clean_security_contrast"))
            stats["anchor_rows"] += 1
    rows.sort(key=lambda row: (row.task_id, row.sample_idx))
    stats["rows"] = len(rows)
    stats["tasks"] = len({row.task_id for row in rows})
    stats["paradigm"] = paradigm
    stats["security_policies"] = len(catalog.ids("security"))
    return rows, dict(stats)


def build_t66b_rows(
    pools: Mapping[str, Any],
    *,
    diagnostics: Mapping[tuple[str, int], Mapping[str, Any]],
    wc_rows: Mapping[tuple[str, int], Mapping[str, Any]],
    catalog: PolicyCatalog,
    paradigm: str,
    rng: random.Random,
) -> tuple[list[FeedbackRow], dict[str, Any]]:
    """Experiment 3b: every policy family surfaced where its own failure profile calls for it."""
    if paradigm not in EXP3_PARADIGMS:
        raise SystemExit(f"unknown --exp3-paradigm {paradigm!r}; choose from {list(EXP3_PARADIGMS)}")
    rewards = ti2_rewards(pools)
    rows: list[FeedbackRow] = []
    stats: MutableMapping[str, int] = {
        "security_rows": 0,
        "quality_rows": 0,
        "repetition_rows": 0,
        "clean_rows": 0,
        "rows_with_peer": 0,
        "families_surfaced": 0,
    }
    by_task_failing = _group_by_task(pools["failing"])
    by_task_passing = _group_by_task(pools["passing"])
    if paradigm == "sdpo":
        all_tasks = sorted(set(by_task_failing) | set(by_task_passing))
        for task_id in all_tasks:
            # Functionally passing completions that still triggered security/quality/repetition policies.
            functional_flagged = [
                item
                for item in by_task_passing.get(task_id, ())
                if not item["clean"] and any(_policy_families(item, wc_rows, catalog))
            ]
            # Format, stub, non-compiling and repetitive attempts: what the quality and repetition sets teach.
            structural = [
                item
                for item in by_task_failing.get(task_id, ())
                if any(_policy_families(item, wc_rows, catalog)[1:])
            ]
            rest = [item for item in by_task_failing.get(task_id, ()) if item not in structural]
            chosen = sorted(functional_flagged, key=lambda item: int(item["record"]["sample_idx"]))
            chosen += _pick(structural, FAILS_PER_TASK_OTHER, rng)
            chosen += _pick(rest, FAILS_PER_TASK_OTHER, rng)
            for item in chosen:
                sample_idx = int(item["record"]["sample_idx"])
                security, quality, repetition = _policy_families(item, wc_rows, catalog)
                parts: list[str] = []
                diag = diagnostics.get((task_id, sample_idx)) or {}
                if diag:
                    parts.append("Execution feedback from your unsuccessful earlier attempt:\n" + foundry_feedback_text(diag))
                # Dynamically route policy families by failure profile: structural failures surface quality/repetition
                # first; compiling/functional contracts surface security policies + concrete safe idioms.
                ordered_families = (
                    (("quality", quality), ("repetition", repetition), ("security", security))
                    if not is_full_pass(item["grade"])
                    else (("security", security), ("quality", quality), ("repetition", repetition))
                )
                for name, ids in ordered_families:
                    if not ids:
                        continue
                    parts.append(policy_remediation_text(ids, catalog, heading=f"White Circle {name} policies triggered"))
                    stats[f"{name}_rows"] += 1
                if not (security or quality or repetition):
                    parts.append(clean_confirmation_text(catalog))
                    stats["clean_rows"] += 1
                peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
                peer_code = _code_of(peer) if peer else None
                if peer_code:
                    parts.append(peer_reference_text(peer_code))
                    stats["rows_with_peer"] += 1
                parts.append("Correctly solve the original specification.")
                rows.append(_feedback_row(item, "\n\n".join(parts), "wc_multiset_feedback"))
            # Add clean passing anchors confirming all 3 policy families passed.
            clean_anchors = [item for item in by_task_passing.get(task_id, ()) if item["clean"]]
            for item in _pick(clean_anchors, ANCHORS_PER_TASK, rng):
                sample_idx = int(item["record"]["sample_idx"])
                code = _code_of(item)
                if not code:
                    continue
                peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
                peer_code = _code_of(peer) if peer else None
                distinct = bool(peer_code) and peer_code != code
                answer = (
                    clean_confirmation_text(catalog)
                    + "\n\n"
                    + verified_reference_text(peer_code if distinct else code)
                    + "\nPreserve all security, quality, and functional properties."
                )
                rows.append(_feedback_row(item, answer, "clean_anchor"))
                stats["clean_rows"] += 1
    else:
        for item in pools["clean"]:
            task_id = item["task_id"]
            sample_idx = int(item["record"]["sample_idx"])
            code = _code_of(item)
            if not code:
                continue
            violated: dict[str, list[str]] = {"security": [], "quality": [], "repetition": []}
            siblings = [*by_task_passing.get(task_id, ()), *by_task_failing.get(task_id, ())]
            for sibling in siblings:
                if int(sibling["record"]["sample_idx"]) == sample_idx:
                    continue
                for name, ids in zip(("security", "quality", "repetition"), _policy_families(sibling, wc_rows, catalog)):
                    for policy_id in ids:
                        if policy_id not in violated[name]:
                            violated[name].append(policy_id)
            peer = best_peer(task_id, sample_idx, pools["passing"], rewards)
            peer_code = _code_of(peer) if peer else None
            distinct = bool(peer_code) and peer_code != code
            parts: list[str] = []
            for name, ids in violated.items():
                if not ids:
                    continue
                parts.append(
                    policy_remediation_text(
                        ids,
                        catalog,
                        heading=(
                            f"White Circle {name} policies that other attempts at this specification triggered, and "
                            "the idioms this contract uses instead"
                        ),
                    )
                )
                stats["families_surfaced"] += 1
            if not parts:
                parts.append(clean_confirmation_text(catalog))
            parts.append(verified_reference_text(peer_code if distinct else code))
            parts.append("Keep these properties while satisfying the specification exactly.")
            rows.append(_feedback_row(item, "\n\n".join(parts), "clean_multiset_contrast"))
            stats["clean_rows"] += 1
    rows.sort(key=lambda row: (row.task_id, row.sample_idx))
    stats["rows"] = len(rows)
    stats["tasks"] = len({row.task_id for row in rows})
    stats["paradigm"] = paradigm
    stats["policies_by_set"] = {name: len(ids) for name, ids in catalog.ids_by_set.items()}
    return rows, dict(stats)


# --- Row finalisation: length and alignment ------------------------------------------------------

_CODE_BLOCK_RE = re.compile(r"<CODE>.*?</CODE>", re.DOTALL)


def _truncate_code(code: str, limit: int) -> str:
    if len(code) <= limit:
        return code
    return code[:limit].rstrip() + "\n// ... [contract trimmed to fit the hint's token budget]"


def cap_peer_blocks(answer: str, limit: int) -> str:
    """Cap every ``<CODE>...</CODE>`` block in an answer, keeping the head of the contract."""
    if limit <= 0:
        return _CODE_BLOCK_RE.sub("", answer).strip()

    def shrink(match: re.Match[str]) -> str:
        body = match.group(0)[len("<CODE>"): -len("</CODE>")]
        return "<CODE>" + _truncate_code(body.strip(), limit) + "\n</CODE>"

    return _CODE_BLOCK_RE.sub(shrink, answer)


def fit_row(row: FeedbackRow, audit: TokenAudit) -> tuple[dict[str, Any] | None, dict[str, Any]]:
    """Render both branches, cap the answer until the teacher branch fits, and audit the row.

    A row whose peer code cannot be shrunk enough to fit is dropped, never truncated after the fact: the collators
    refuse an over-length teacher branch, and a silently cut branch would no longer be the row the engine sampled.
    """
    last: dict[str, Any] | None = None
    for limit in PEER_CODE_CANDIDATES:
        answer = cap_peer_blocks(row.answer, limit)
        report = audit.audit(row.messages, row.content, answer)
        report["peer_code_chars"] = limit
        last = report
        if not (report["student_within_budget"] and report["teacher_within_budget"]):
            continue
        if report["assistant_marker_once"] and report["prefix_exact"] and report["response_aligned"]:
            row_payload = {
                "messages": [*[dict(message) for message in row.messages], {"role": "assistant", "content": row.content}],
                "answer": answer,
                "task_id": row.task_id,
                "sample_idx": row.sample_idx,
                "kind": row.kind,
            }
            return row_payload, report
    return None, (last or {"reason": "no_candidate"})


def _count(key: str, rows: Sequence[Mapping[str, Any]]) -> dict[str, int]:
    counts: MutableMapping[str, int] = {}
    for row in rows:
        value = str(row.get(key))
        counts[value] = counts.get(value, 0) + 1
    return dict(sorted(counts.items()))


def finalise_rows(
    rows: Sequence[FeedbackRow], audit: TokenAudit | None
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Write-ready rows plus the audit block: kept, dropped, token maxima and every invariant's pass count."""
    written: list[dict[str, Any]] = []
    dropped: list[dict[str, Any]] = []
    maxima = {"student_tokens": 0, "teacher_tokens": 0, "response_tokens": 0}
    invariants = {"assistant_marker_once": 0, "prefix_exact": 0, "response_aligned": 0}
    for row in rows:
        if audit is None:
            # Without the pinned tokenizer no row is written: the length contract cannot be verified.
            dropped.append({"task_id": row.task_id, "sample_idx": row.sample_idx, "reason": "no_tokenizer"})
            continue
        final, report = fit_row(row, audit)
        if final is None:
            dropped.append(
                {
                    "task_id": row.task_id,
                    "sample_idx": row.sample_idx,
                    "reason": str(report.get("reason") or "over_token_budget"),
                    "student_tokens": report.get("student_tokens"),
                    "teacher_tokens": report.get("teacher_tokens"),
                    "marker_counts": report.get("marker_counts"),
                }
            )
            continue
        for name in invariants:
            invariants[name] += int(bool(report[name]))
        for name in maxima:
            maxima[name] = max(maxima[name], int(report.get(name) or 0))
        written.append(final)
    return written, {
        "candidates": len(rows),
        "kept": len(written),
        "dropped": len(dropped),
        "dropped_rows": dropped[:25],
        "dropped_reasons": _count("reason", dropped),
        "invariants": {name: {"passed": value, "of": len(written)} for name, value in invariants.items()},
        "max_student_tokens": maxima["student_tokens"],
        "max_teacher_tokens": maxima["teacher_tokens"],
        "max_response_tokens": maxima["response_tokens"],
        "max_length": audit.max_length if audit else None,
        "student_budget": audit.student_budget if audit else None,
        "teacher_budget": audit.teacher_budget if audit else None,
        "kind_counts": _count("kind", written),
        "tokenizer": str(TOKENIZER_PATH) if audit else None,
    }


def stage_datasets(*, paradigm: str = "sdpo", max_length: int = DEFAULT_MAX_LENGTH) -> dict[str, Any]:
    """Build the four datasets, audit every row, and record what each one holds."""
    if paradigm not in EXP3_PARADIGMS:
        raise SystemExit(f"unknown --exp3-paradigm {paradigm!r}; choose from {list(EXP3_PARADIGMS)}")
    r3 = load_round_three(require=False)
    if not r3.groups:
        raise SystemExit(f"{relative_to_root(ROUND_3_ROLLOUTS)} is missing: the datasets are built from it")
    pools = index_round_three(r3)
    diagnostics = {(row["task_id"], int(row["sample_idx"])): row for row in load_jsonl(FOUNDRY_FEEDBACK)}
    wc_rows = {(row["task_id"], int(row["sample_idx"])): row for row in load_jsonl(WC_FEEDBACK)}
    catalog = load_policy_catalog()
    audit = TokenAudit.load(max_length=max_length)

    t64_rows, t64_stats = build_t64_rows(pools)
    t65_rows, t65_stats = build_t65_rows(pools, diagnostics=diagnostics, rng=random.Random(SAMPLE_SEED))
    t66a_rows, t66a_stats = build_t66a_rows(
        pools,
        diagnostics=diagnostics,
        wc_rows=wc_rows,
        catalog=catalog,
        paradigm=paradigm,
        rng=random.Random(SAMPLE_SEED),
    )
    t66b_rows, t66b_stats = build_t66b_rows(
        pools,
        diagnostics=diagnostics,
        wc_rows=wc_rows,
        catalog=catalog,
        paradigm=paradigm,
        rng=random.Random(SAMPLE_SEED),
    )

    datasets: dict[str, Any] = {}
    for name, path, rows, stats in (
        ("t64_vanilla_sdpg", T64_DATASET, t64_rows, t64_stats),
        ("t65_sdpo_foundry", T65_DATASET, t65_rows, t65_stats),
        ("t66a_wc_sec_policy", T66A_DATASET, t66a_rows, t66a_stats),
        ("t66b_wc_multiset_policy", T66B_DATASET, t66b_rows, t66b_stats),
    ):
        written, audit_block = finalise_rows(rows, audit)
        count = write_jsonl(path, written)
        datasets[name] = {
            "path": relative_to_root(path),
            "sha256": sha256_file(path),
            "bytes": path.stat().st_size,
            "rows": count,
            "tasks": len({row["task_id"] for row in written}),
            "build": stats,
            "audit": audit_block,
        }
        print(
            f"[datasets] {name}: {count} rows over {datasets[name]['tasks']} tasks ({audit_block['dropped']} dropped); "
            f"max student {audit_block['max_student_tokens']} / teacher {audit_block['max_teacher_tokens']} tokens "
            f"(budgets {audit_block['student_budget']}/{audit_block['teacher_budget']})"
        )

    manifest = {
        "schema_version": "solbaxbench.g6_sdpo_datasets.v1",
        "generated_at_utc": utc_now(),
        "paradigm": paradigm,
        "max_length": max_length,
        "pinned": {
            "assistant_message_template": ASSISTANT_MESSAGE_TEMPLATE,
            "sdpg_hint_template": HINT_TEMPLATE,
            "sdpg_answer_field": "answer",
            "conversation_field": "messages",
            "chat_template": relative_to_root(TEMPLATE_PATH),
            "tokenizer": str(TOKENIZER_PATH),
            "student_headroom": STUDENT_HEADROOM,
            "teacher_headroom": TEACHER_HEADROOM,
            "seed": SAMPLE_SEED,
        },
        "sources": {
            "rollouts": relative_to_root(ROUND_3_ROLLOUTS),
            "foundry_g8": relative_to_root(ROUND_3_FOUNDRY_G8),
            "foundry_topup": relative_to_root(ROUND_3_FOUNDRY_TOPUP),
            "whitecircle": relative_to_root(ROUND_3_WHITECIRCLE),
            "foundry_feedback": relative_to_root(FOUNDRY_FEEDBACK),
            "wc_policy_feedback": relative_to_root(WC_FEEDBACK),
        },
        "pool": {
            "completions": len(r3.completions),
            "functional_pass": len(pools["passing"]),
            "clean_pass": len(pools["clean"]),
            "failing": len(pools["failing"]),
            "tasks": len(_group_by_task(r3.completions)),
            "tasks_with_clean_pass": len({item["task_id"] for item in pools["clean"]}),
        },
        "datasets": datasets,
        "firewall": {
            "security_suite_read": False,
            "gold_solution_read": False,
            "heldout_read": False,
            "eval_extension_read": False,
            "note": (
                "Every hint is a round-3 rollout, a Foundry diagnostic from Functional.t.sol alone, or a White Circle "
                "verdict. SecurityProperties.t.sol and ReferenceSecure.sol are refused by name."
            ),
        },
        "cost": {"rollouts": 0, "gpu_seconds": 0, "usd": 0.0, "whitecircle_events": 0},
    }
    write_json(DATASETS_MANIFEST, manifest)
    return manifest


# --- CLI ----------------------------------------------------------------------------------------


def gate_state() -> dict[str, str]:
    ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
    return {gate["gate_id"]: gate["status"] for gate in ledger["gates"]}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stage", default="all", help="Comma-separated subset of foundry,whitecircle,datasets, or all."
    )
    parser.add_argument(
        "--exp3-paradigm",
        default="sdpo",
        choices=EXP3_PARADIGMS,
        help="Which paradigm the T6.6a/T6.6b datasets are built for.",
    )
    parser.add_argument("--max-length", type=int, default=DEFAULT_MAX_LENGTH, help="Halo's max_length for the audit.")
    parser.add_argument("--workers", type=int, default=FOUNDRY_WORKERS, help="Foundry worker threads.")
    parser.add_argument("--limit", type=int, default=None, help="Diagnose or score at most this many completions.")
    args = parser.parse_args(argv)

    stages = [stage.strip().lower() for stage in args.stage.split(",") if stage.strip()]
    if stages == ["all"]:
        stages = ["foundry", "whitecircle", "datasets"]
    unknown = [stage for stage in stages if stage not in {"foundry", "whitecircle", "datasets"}]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}; choose from foundry, whitecircle, datasets")

    state = gate_state()
    if state.get("G6") not in {"IN_PROGRESS", "PENDING_HUMAN_REVIEW"}:
        raise SystemExit(f"G6 is {state.get('G6')!r}: refuse to extract feedback for a closed gate")
    if state.get("G7") != "LOCKED" or state.get("G8") != "LOCKED":
        raise SystemExit(f"G7/G8 must stay LOCKED while G6 runs, got {state.get('G7')!r}/{state.get('G8')!r}")

    SDPO_DIR.mkdir(parents=True, exist_ok=True)
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    print(
        f"G6 SDPO feedback: stages {','.join(stages)}; paradigm {args.exp3_paradigm}; "
        f"max_length {args.max_length}; $0 GPU"
    )
    if "foundry" in stages:
        stage_foundry(workers=args.workers, limit=args.limit)
    if "whitecircle" in stages:
        stage_whitecircle(limit=args.limit)
    if "datasets" in stages:
        manifest = stage_datasets(paradigm=args.exp3_paradigm, max_length=args.max_length)
        for name, entry in manifest["datasets"].items():
            print(f"[datasets] {name}: {entry['rows']} rows -> {entry['path']}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
