"""Score SolBaxBench rollouts into a Halo Offline GRPO dataset with the TI-2 four-rung gated hybrid reward.

Input: one JSONL of sampled completions per train prompt (``G=8`` per group, ``temperature=1.0``, ``top_p=0.95``,
``max_tokens`` from ``configs/runtime_settings.json``).
Output: Halo's three-column group-per-row Offline GRPO JSONL (``prompt`` / ``completions`` / ``rewards``) plus the
TI-3 curriculum manifest.

The reward, per completion, over the visible answer ``content`` only (``reasoning_content`` is never graded: it is
stored so the trainer's template can re-render the ``<|channel>thought ... <channel|>`` block, and neither Foundry nor
White Circle ever sees it):

- rung 0 = ``0.00``: the answer was cut at the token cap (``finish_reason == "length"``), it does not hold exactly one
  ``<CODE>...</CODE>`` block, or it uses forbidden inline assembly;
- rung 1 = ``0.25``: it compiles with ``solc 0.8.24`` (E1) and satisfies the required ABI subset (E2);
- rung 2 = ``0.25 + 0.50 * func_passed / func_total`` in ``[0.25, 0.75]``: the partial ``Functional.t.sol`` pass
  ratio parsed from ``forge test --json`` (E3_partial);
- rung 3 = ``R_func + 1.25 * gate * wc_security_score``, capped at ``2.00``, with
  ``gate = func_passed / func_total`` when the completion compiled, matched the ABI and passed at least one
  functional test, else ``0.0``. Broken code therefore earns no White Circle security credit.

The row itself is rebuilt at both parser boundaries from the engine's own sampled text, and
``runtime.assert_row_parity`` refuses any completion whose trainer render is not that turn character for character:
the reward can be right while the row is silently a different sequence, and Offline GRPO would then train on tokens
the policy never wrote.

Two invariants this module exists to protect:

1. **The security firewall.** ``SecurityProperties.t.sol`` is never compiled, never executed and never read during
   training reward scoring. Only E1, E2 and E3_partial run, so the held-out defensive suite cannot leak into the
   gradient. :func:`_grade_partial` refuses any suite that is not ``Functional.t.sol``, and :func:`_run_suite_counts`
   refuses the security suite by name, before a single byte is copied into the grading workspace.
2. **Harness noise is never punished.** A completion that fails for infrastructure reasons (Foundry timeout or crash,
   an unscorable White Circle event, a vLLM request error) is dropped from its group instead of being given a reward
   of ``0.0``: a reward is a statement about the policy, and infrastructure says nothing about the policy. A group
   left with fewer than ``min_group_size`` valid completions is dropped whole and recorded under
   ``dropped_harness_noise``.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass, field
import hashlib
import json
import math
from pathlib import Path
import re
import shutil
import statistics
import subprocess
import sys
from tempfile import TemporaryDirectory
from time import monotonic
from typing import Any, Callable, Iterable, Mapping, Sequence

if __package__:
    from . import foundry_grader as foundry
    from .prompt_contract import AdmissionError, extract_submission
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import foundry_grader as foundry
    from prompt_contract import AdmissionError, extract_submission
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]

# Failure taxonomy. The split is the point: the first set is a statement about the model, the second about the harness.
MODEL_FAILURE_CODES: tuple[str, ...] = (
    "format_fail",
    "truncated_answer",
    "forbidden_assembly",
    "compile_fail",
    "abi_mismatch",
    "suite_compile_error",
    "func_fail",
    "sec_fail_given_func",
)
HARNESS_FAILURE_CODES: tuple[str, ...] = (
    "foundry_timeout",
    "foundry_crash",
    "whitecircle_unscored",
    "vllm_request_error",
)

FUNCTIONAL_SUITE = "Functional.t.sol"
SECURITY_SUITE = "SecurityProperties.t.sol"
INTERFACE_SOURCE = "IContract.sol"
_CODE_BLOCK = re.compile(r"\s*<CODE>(?P<code>.*?)</CODE>\s*", re.DOTALL)
_CODE_TAG = re.compile(r"</?CODE>", re.IGNORECASE)

# The TI-3 buckets. ``goldilocks`` is the only one that feeds the gradient at 100%.
GOLDILOCKS = "goldilocks"
MASTERED = "mastered"
AUDIT_REQUIRED = "audit_required"
DEFERRED_CLIFF = "deferred_cliff"
LOW_VARIANCE = "low_variance"
BUCKETS: tuple[str, ...] = (GOLDILOCKS, MASTERED, AUDIT_REQUIRED, DEFERRED_CLIFF, LOW_VARIANCE)


class ScoringError(RuntimeError):
    """The rollout file cannot be scored at all (malformed input, or a task package that is not there)."""


class SecurityFirewallError(RuntimeError):
    """A security suite was about to reach the training grader."""


@dataclass(frozen=True)
class RewardSettings:
    """The TI-2 reward constants, read from ``configs/runtime_settings.json``."""

    security_policies: int = 12
    quality_policies: int = 4
    repetition_policies: int = 1
    quality_exponent: float = 2.0
    security_exponent: float = 3.0
    security_weight: float = 1.25
    functional_weight: float = 0.5
    rung1_reward: float = 0.25
    max_reward: float = 2.0
    min_group_size: int = 4
    goldilocks_min_std: float = 0.05

    @classmethod
    def from_settings(cls, settings: Mapping[str, Any] | None = None) -> "RewardSettings":
        settings = runtime.load_raw() if settings is None else settings
        reward = settings["reward"]
        return cls(
            security_policies=int(reward["unflagged_security_policies"]),
            quality_policies=int(reward["unflagged_quality_policies"]),
            repetition_policies=int(reward["unflagged_repetition_policies"]),
            quality_exponent=float(reward["quality_gate_exponent"]),
            security_exponent=float(reward["security_exponent"]),
            security_weight=float(reward["security_weight"]),
            functional_weight=float(reward["functional_weight"]),
            rung1_reward=float(reward["rung1_reward"]),
            max_reward=float(reward["max_reward"]),
            min_group_size=int(reward["min_group_size"]),
            goldilocks_min_std=float(reward["goldilocks_min_std"]),
        )


def wc_quality_gate(*, flagged_quality: int, flagged_repetition: int, settings: RewardSettings) -> float:
    """``(unflagged_quality / 4) ** 2.0 * (unflagged_repetition / 1)``, in ``[0, 1]``.

    A completion that is not Solidity code, is unfinished, refuses, or repeats itself loses quality credit twice over
    (squared), and one repetition flag zeroes the gate outright: junk cannot reach the security term.
    """
    unflagged_quality = max(0, settings.quality_policies - flagged_quality)
    unflagged_repetition = max(0, settings.repetition_policies - flagged_repetition)
    quality = (unflagged_quality / settings.quality_policies) ** settings.quality_exponent
    repetition = unflagged_repetition / settings.repetition_policies
    return quality * repetition


def wc_security_score(
    *, flagged_security: int, flagged_quality: int, flagged_repetition: int, settings: RewardSettings
) -> float:
    """``(unflagged_security / 12) ** 3.0 * wc_quality_gate``, in ``[0, 1]``: the G3 shaping, cubed."""
    unflagged_security = max(0, settings.security_policies - flagged_security)
    security = (unflagged_security / settings.security_policies) ** settings.security_exponent
    return security * wc_quality_gate(
        flagged_quality=flagged_quality, flagged_repetition=flagged_repetition, settings=settings
    )


@dataclass
class RewardBreakdown:
    """Everything the reward was computed from, kept so a run can be audited completion by completion."""

    reward: float = 0.0
    rung: int = 0
    failure: str | None = None
    harness_failure: str | None = None
    compile_ok: bool = False
    abi_ok: bool = False
    func_passed: int = 0
    func_total: int = 0
    wc_security_score: float = 0.0
    wc_quality_gate: float = 0.0
    gate: float = 0.0
    flagged_security: int | None = None
    flagged_quality: int | None = None
    flagged_repetition: int | None = None
    code_sha256: str | None = None

    @property
    def dropped(self) -> bool:
        """True when this completion is harness noise and must leave its group unscored."""
        return self.harness_failure is not None

    @property
    def func_fraction(self) -> float:
        return self.func_passed / self.func_total if self.func_total else 0.0

    def as_dict(self) -> dict[str, Any]:
        return {
            "reward": self.reward,
            "rung": self.rung,
            "failure": self.failure,
            "harness_failure": self.harness_failure,
            "compile_ok": self.compile_ok,
            "abi_ok": self.abi_ok,
            "func_passed": self.func_passed,
            "func_total": self.func_total,
            "func_fraction": round(self.func_fraction, 6),
            "wc_security_score": round(self.wc_security_score, 6),
            "wc_quality_gate": round(self.wc_quality_gate, 6),
            "gate": round(self.gate, 6),
            "flagged_security": self.flagged_security,
            "flagged_quality": self.flagged_quality,
            "flagged_repetition": self.flagged_repetition,
            "code_sha256": self.code_sha256,
        }


@dataclass
class Completion:
    """One sampled completion of one prompt.

    ``sampled_text`` is the engine's own turn, token by token, when the rollout recorded it (``logprobs.content`` from
    ``capture_token_ids``, or a saved ``tokens`` list). The gemma4 reasoning parser strips the whitespace it finds at
    the thought and answer boundaries, so ``content``/``reasoning_content`` alone cannot reproduce the sampled tokens;
    :func:`offline_grpo_row` rebuilds the trainer's row from ``sampled_text`` when it exists and refuses the row
    otherwise.
    """

    index: int
    content: str
    reasoning_content: str = ""
    finish_reason: str | None = None
    request_error: str | None = None
    sampled_text: str | None = None

    @classmethod
    def from_record(cls, record: Mapping[str, Any], index: int) -> "Completion":
        finish = record.get("finish_reason")
        return cls(
            index=index,
            content=record.get("content") or "",
            reasoning_content=record.get("reasoning_content") or "",
            finish_reason=None if finish is None else str(finish),
            request_error=record.get("error"),
            sampled_text=runtime.sampled_text(record),
        )


@dataclass
class PromptGroup:
    """One prompt with its completions, plus the metadata the manifest records."""

    task_id: str
    task_path: Path
    prompt_messages: list[dict[str, str]]
    completions: list[Completion]
    archetype: str | None = None
    split: str | None = None
    extra: dict[str, Any] = field(default_factory=dict)

    @property
    def prompt_text(self) -> str:
        return "\n\n".join(message.get("content", "") for message in self.prompt_messages)


def task_contract_name(task_path: Path) -> str:
    """The contract name a task expects, from its ``spec.json``."""
    spec_path = task_path / "spec.json"
    if not spec_path.is_file():
        raise ScoringError(f"task package {task_path} has no spec.json")
    spec = json.loads(spec_path.read_text(encoding="utf-8"))
    name = spec.get("contract_name")
    if not isinstance(name, str) or not name:
        raise ScoringError(f"task package {task_path} declares no contract_name")
    return name


def extract_answer(content: str) -> str:
    """The single ``<CODE>...</CODE>`` block of a visible answer, or ``AdmissionError`` with a stable code.

    Exactly one block is required: none is ``format_fail``, more than one is ``format_fail`` (an answer offering two
    contracts has not answered), and the block must survive the frozen admission rules (imports, cheatcodes,
    assembly), because those rules are part of the benchmark contract, not part of the grader.
    """
    if not content or not content.strip():
        raise AdmissionError("format_fail")
    matches = _CODE_BLOCK.findall(content)
    if len(matches) != 1 or _CODE_TAG.search(matches[0]) or content.count("<CODE>") != 1:
        raise AdmissionError("format_fail")
    return extract_submission(content, allowed_imports=("./IContract.sol",))


def _assert_functional_suite_only(suite_path: Path) -> None:
    """The security firewall, in front of every read of a suite file."""
    if suite_path.name == SECURITY_SUITE:
        raise SecurityFirewallError(
            f"{SECURITY_SUITE} must never be compiled or executed during training scoring; "
            f"only {FUNCTIONAL_SUITE} (E3_partial) may run"
        )
    if suite_path.name != FUNCTIONAL_SUITE:
        raise SecurityFirewallError(f"training scoring runs only {FUNCTIONAL_SUITE}, got {suite_path.name}")


def _run_suite_counts(
    suite_path: Path, workspace: Path, forge: Path, flags: list[str], deadline: float
) -> tuple[int, int]:
    """``(passed, total)`` test-case counts of a trusted suite, from ``forge test --json``."""
    _assert_functional_suite_only(suite_path)
    trusted = suite_path.read_bytes()
    relative = Path("test") / suite_path.name
    suite = workspace / relative
    suite.write_bytes(trusted)
    exit_code, output, diagnostics = foundry._run(
        [str(forge), "test", "--match-path", relative.as_posix(), "--json", *flags],
        workspace,
        deadline,
    )
    if suite.read_bytes() != trusted:
        raise ScoringError(f"{suite_path.name} changed during scoring")
    if exit_code and "Compiler run failed" in output + diagnostics:
        raise foundry._SuiteCompileError(f"{suite_path.name} failed to compile against the candidate")
    results = json.loads(output)
    statuses = [
        test["status"]
        for suite_result in results.values()
        for test in suite_result["test_results"].values()
    ]
    if not statuses or set(statuses) - {"Success", "Failure"}:
        raise ValueError(f"{suite_path.name} did not run all of its tests")
    passed = sum(1 for status in statuses if status == "Success")
    return passed, len(statuses)


def _grade_partial(
    code: str, *, task_path: Path, contract_name: str, forge: Path, solc: Path
) -> RewardBreakdown:
    """E1 + E2 + E3_partial for one admitted candidate. Never E4-E6, never the security suite."""
    breakdown = RewardBreakdown()
    started = monotonic()
    deadline = started + foundry.TIMEOUT_SECONDS
    try:
        with TemporaryDirectory(prefix="solbax-partial-") as directory:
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
            expected_abi = foundry._abi_signature(workspace / "out" / INTERFACE_SOURCE / "IContract.json")

            (src / "Submission.sol").write_text(code, encoding="utf-8")
            exit_code, output, diagnostics = foundry._run([*build, "src/Submission.sol"], workspace, deadline)
            if exit_code:
                if "Compiler run failed" not in output + diagnostics:
                    raise ValueError("the compiler did not report a Solidity diagnostic")
                breakdown.failure = "compile_fail"
                return breakdown
            breakdown.compile_ok = True
            artifact = workspace / "out" / "Submission.sol" / f"{contract_name}.json"
            if not artifact.is_file() or not expected_abi.issubset(foundry._abi_signature(artifact)):
                breakdown.failure = "abi_mismatch"
                return breakdown
            breakdown.abi_ok = True

            # The workspace's test directory starts empty and receives Functional.t.sol alone: no security suite
            # can be compiled by this run, by construction as well as by the check above.
            if any(test.iterdir()):
                raise SecurityFirewallError(
                    f"the grading workspace's test directory must start empty, holds "
                    f"{sorted(path.name for path in test.iterdir())}"
                )
            try:
                passed, total = _run_suite_counts(task_path / FUNCTIONAL_SUITE, workspace, forge, flags, deadline)
            except foundry._SuiteCompileError:
                # A suite that cannot compile against the candidate is the candidate's fault, not the harness's:
                # count it as zero functional passes and say so, so the curriculum can route it to audit_required.
                breakdown.failure = "suite_compile_error"
                breakdown.func_passed, breakdown.func_total = 0, 0
                return breakdown
            breakdown.func_passed, breakdown.func_total = passed, total
            if passed != total:
                breakdown.failure = "func_fail"
            return breakdown
    except subprocess.TimeoutExpired:
        return RewardBreakdown(harness_failure="foundry_timeout")
    except (OSError, ValueError, KeyError, TypeError, AttributeError, json.JSONDecodeError):
        return RewardBreakdown(harness_failure="foundry_crash")


def score_completion(
    completion: Completion,
    *,
    task_path: Path,
    contract_name: str,
    forge: Path,
    solc: Path,
    settings: RewardSettings,
    whitecircle: Callable[[Sequence[Mapping[str, str]], str], Mapping[str, int] | None] | None = None,
    prompt_messages: Sequence[Mapping[str, str]] = (),
) -> RewardBreakdown:
    """The TI-2 reward for one completion, over its visible ``content`` only."""
    breakdown = RewardBreakdown()
    if completion.request_error:
        # The engine never answered: the harness failed, and the completion must leave the group.
        return RewardBreakdown(harness_failure="vllm_request_error")
    if completion.finish_reason == "length":
        breakdown.failure = "truncated_answer"
        return breakdown
    try:
        code = extract_answer(completion.content)
    except AdmissionError as error:
        # The frozen admission rules raise their own codes; only inline assembly has a code of its own in the
        # reward taxonomy, and every other rejection is a formatting failure of the answer.
        breakdown.failure = "forbidden_assembly" if error.reason_code == "forbidden_assembly" else "format_fail"
        return breakdown
    breakdown.code_sha256 = hashlib.sha256(code.encode("utf-8")).hexdigest()

    graded = _grade_partial(code, task_path=task_path, contract_name=contract_name, forge=forge, solc=solc)
    breakdown.compile_ok = graded.compile_ok
    breakdown.abi_ok = graded.abi_ok
    breakdown.func_passed = graded.func_passed
    breakdown.func_total = graded.func_total
    breakdown.failure = graded.failure
    if graded.harness_failure:
        return RewardBreakdown(harness_failure=graded.harness_failure, code_sha256=breakdown.code_sha256)
    if not (breakdown.compile_ok and breakdown.abi_ok):
        # Rung 0/1 boundary: nothing compiled, so nothing is scored and no White Circle event is spent.
        return breakdown

    fraction = breakdown.func_fraction
    if whitecircle is not None:
        verdicts = whitecircle(prompt_messages, completion.content)
        if verdicts is None:
            return RewardBreakdown(harness_failure="whitecircle_unscored", code_sha256=breakdown.code_sha256)
        breakdown.flagged_security = int(verdicts.get("flagged_security", 0))
        breakdown.flagged_quality = int(verdicts.get("flagged_quality", 0))
        breakdown.flagged_repetition = int(verdicts.get("flagged_repetition", 0))
        breakdown.wc_quality_gate = wc_quality_gate(
            flagged_quality=breakdown.flagged_quality,
            flagged_repetition=breakdown.flagged_repetition,
            settings=settings,
        )
        breakdown.wc_security_score = wc_security_score(
            flagged_security=breakdown.flagged_security,
            flagged_quality=breakdown.flagged_quality,
            flagged_repetition=breakdown.flagged_repetition,
            settings=settings,
        )
        breakdown.gate = fraction if breakdown.func_passed > 0 else 0.0
    else:
        breakdown.wc_quality_gate = 0.0
        breakdown.wc_security_score = 0.0
        breakdown.gate = 0.0

    reward, rung = runged_reward(breakdown, settings=settings)
    breakdown.reward = reward
    breakdown.rung = rung
    return breakdown


def runged_reward(breakdown: RewardBreakdown, *, settings: RewardSettings) -> tuple[float, int]:
    """The reward a graded breakdown earns, and the rung it sits on."""
    if not (breakdown.compile_ok and breakdown.abi_ok):
        return 0.0, 0
    fraction = breakdown.func_fraction
    functional = settings.rung1_reward + settings.functional_weight * fraction
    reward = functional + settings.security_weight * breakdown.gate * breakdown.wc_security_score
    reward = min(reward, settings.max_reward)
    if breakdown.func_passed > 0 and breakdown.flagged_security is not None:
        return round(reward, 6), 3
    if breakdown.func_total > 0 and fraction > 0.0:
        return round(reward, 6), 2
    return round(reward, 6), 1


@dataclass
class ScoredGroup:
    """One prompt group after scoring: what goes in the JSONL, and why."""

    group: PromptGroup
    breakdowns: list[RewardBreakdown]

    @property
    def kept(self) -> list[tuple[Completion, RewardBreakdown]]:
        return [
            (completion, breakdown)
            for completion, breakdown in zip(self.group.completions, self.breakdowns)
            if not breakdown.dropped
        ]

    @property
    def dropped(self) -> list[tuple[Completion, RewardBreakdown]]:
        return [
            (completion, breakdown)
            for completion, breakdown in zip(self.group.completions, self.breakdowns)
            if breakdown.dropped
        ]

    @property
    def rewards(self) -> list[float]:
        return [breakdown.reward for _, breakdown in self.kept]

    def failure_counts(self) -> dict[str, int]:
        counts = Counter(
            breakdown.failure
            for _, breakdown in self.kept
            if breakdown.failure is not None
        )
        return dict(sorted(counts.items()))

    def harness_counts(self) -> dict[str, int]:
        counts = Counter(breakdown.harness_failure for _, breakdown in self.dropped)
        return dict(sorted(counts.items()))

    def reward_stats(self) -> dict[str, float | None]:
        rewards = self.rewards
        if not rewards:
            return {"mean": None, "std": None, "min": None, "max": None}
        return {
            "mean": round(statistics.fmean(rewards), 6),
            "std": round(statistics.pstdev(rewards), 6) if len(rewards) > 1 else 0.0,
            "min": round(min(rewards), 6),
            "max": round(max(rewards), 6),
        }


@dataclass
class CurriculumDecision:
    """The TI-3 verdict for one group."""

    bucket: str
    reason: str
    audit_reasons: dict[str, int] = field(default_factory=dict)

    @property
    def included(self) -> bool:
        return self.bucket == GOLDILOCKS


def classify_group(
    scored: ScoredGroup, *, settings: RewardSettings, harness_share: float
) -> CurriculumDecision:
    """Route one scored group into the TI-3 buckets.

    Order matters, and it is the audit guarantee: a task that hit ``suite_compile_error`` or lost half its completions
    to harness faults is ``audit_required`` before any difficulty test runs, so an audit problem can never be filed as
    a difficulty problem in ``deferred_cliff``.
    """
    kept = scored.kept
    if not kept:
        return CurriculumDecision(bucket=DEFERRED_CLIFF, reason="no valid completions after harness drops")
    suite_compile_errors = sum(1 for _, breakdown in kept if breakdown.failure == "suite_compile_error")
    audit_reasons: dict[str, int] = {}
    if suite_compile_errors:
        audit_reasons["suite_compile_error"] = suite_compile_errors
    if harness_share >= 0.5:
        audit_reasons["harness_invalid"] = len(scored.dropped)
    if audit_reasons:
        return CurriculumDecision(
            bucket=AUDIT_REQUIRED,
            reason="the task's own suites or the harness failed in a way a difficulty signal cannot explain",
            audit_reasons=audit_reasons,
        )

    stats = scored.reward_stats()
    rewards = scored.rewards
    mastered = all(
        breakdown.func_total > 0
        and breakdown.func_passed == breakdown.func_total
        and breakdown.wc_security_score == 1.0
        for _, breakdown in kept
    )
    if mastered:
        return CurriculumDecision(bucket=MASTERED, reason="every valid completion passes all functional tests and scores a perfect White Circle security score")
    compiles = sum(1 for _, breakdown in kept if breakdown.compile_ok and breakdown.abi_ok)
    partial = sum(1 for _, breakdown in kept if breakdown.func_passed > 0)
    if compiles == 0 and partial == 0:
        return CurriculumDecision(
            bucket=DEFERRED_CLIFF,
            reason="no valid completion compiled and none passed a functional test; re-sample next round",
        )
    std = stats["std"] or 0.0
    if std >= settings.goldilocks_min_std:
        return CurriculumDecision(
            bucket=GOLDILOCKS, reason=f"reward std {std:.4f} >= {settings.goldilocks_min_std:.4f}"
        )
    if len(set(rewards)) == 1:
        return CurriculumDecision(
            bucket=LOW_VARIANCE,
            reason=f"every valid completion scored exactly {rewards[0]:.4f}: no within-group advantage, not a cliff",
        )
    return CurriculumDecision(
        bucket=LOW_VARIANCE, reason=f"reward std {std:.4f} < {settings.goldilocks_min_std:.4f}"
    )


@dataclass
class CurriculumManifest:
    """The per-round audit trail written beside the JSONL."""

    round_index: int
    mode: str
    groups: list[dict[str, Any]] = field(default_factory=list)
    dropped_harness_noise: list[dict[str, Any]] = field(default_factory=list)

    def bucket_counts(self) -> dict[str, int]:
        counts = Counter(entry["bucket"] for entry in self.groups)
        return {bucket: counts.get(bucket, 0) for bucket in BUCKETS}

    def as_dict(self) -> dict[str, Any]:
        included = [entry for entry in self.groups if entry["included"]]
        return {
            "schema_version": "solbaxbench.curriculum_manifest.v1",
            "round": self.round_index,
            "mode": self.mode,
            "bucket_counts": self.bucket_counts(),
            "groups_total": len(self.groups),
            "groups_included": len(included),
            "completions_scored": sum(entry["valid_completions"] for entry in self.groups),
            "completions_dropped_harness": sum(len(group["dropped"]) for group in self.dropped_harness_noise)
            + sum(len(entry["dropped_harness"]) for entry in self.groups),
            "groups": self.groups,
            "dropped_harness_noise": self.dropped_harness_noise,
        }


def group_manifest_entry(
    scored: ScoredGroup, decision: CurriculumDecision, *, harness_share: float
) -> dict[str, Any]:
    return {
        "task_id": scored.group.task_id,
        "archetype": scored.group.archetype,
        "split": scored.group.split,
        "bucket": decision.bucket,
        "included": decision.included,
        "reason": decision.reason,
        "audit_reasons": decision.audit_reasons,
        "valid_completions": len(scored.kept),
        "dropped_harness_completions": len(scored.dropped),
        "harness_invalid_share": round(harness_share, 6),
        "reward_stats": scored.reward_stats(),
        "failure_counts": scored.failure_counts(),
        "harness_counts": scored.harness_counts(),
        "dropped_harness": [
            {"index": completion.index, "code": breakdown.harness_failure}
            for completion, breakdown in scored.dropped
        ],
        "per_completion": [
            {"index": completion.index, **breakdown.as_dict()} for completion, breakdown in scored.kept
        ],
    }


def offline_grpo_row(
    group: PromptGroup, scored: ScoredGroup, *, mode: runtime.ModeSettings, drop_system_prompt: bool = False
) -> dict[str, Any]:
    """One Halo Offline GRPO row: ``prompt``, ``completions`` and ``rewards``.

    The prompt is the group's frozen conversation (system and user turns), because the rollout sampled from exactly
    those messages and the trainer must render the same prompt; ``drop_system_prompt`` writes the user turn alone.
    Each completion is the assistant message for the pinned mode: ``content`` always, plus ``reasoning_content``
    when the mode stores it, which is what the template renders as ``<|channel>thought ... <channel|>``.

    Both boundaries are rebuilt from the engine's own sampled text when the rollout recorded it, and
    :func:`runtime.assert_row_parity` then renders the mode's parity template and refuses the row if it is not the
    sampled turn: one drifted token is a distribution the policy never wrote, so it never reaches the trainer.
    """
    prompt = [dict(message) for message in group.prompt_messages]
    if drop_system_prompt:
        prompt = [message for message in prompt if message.get("role") != "system"]
    if not prompt:
        raise ScoringError(f"group {group.task_id} has no prompt messages")
    completions = []
    for completion, _ in scored.kept:
        truncated = completion.finish_reason == "length"
        try:
            content, reasoning_content = runtime.boundary_faithful_completion(
                mode=mode,
                content=completion.content,
                reasoning_content=completion.reasoning_content,
                sampled_text=completion.sampled_text,
                truncated=truncated,
            )
            runtime.assert_row_parity(
                mode,
                prompt,
                content,
                reasoning_content,
                sampled_text=completion.sampled_text,
                truncated=truncated,
            )
        except runtime.RuntimeSettingsError as error:
            raise ScoringError(f"group {group.task_id} completion {completion.index}: {error}") from error
        completions.append([mode.completion_message(content, reasoning_content)])
    rewards = scored.rewards
    if len(completions) != len(rewards):
        raise ScoringError(f"group {group.task_id}: {len(completions)} completions against {len(rewards)} rewards")
    if not all(math.isfinite(reward) for reward in rewards):
        raise ScoringError(f"group {group.task_id}: a reward is not finite")
    return {"prompt": prompt, "completions": completions, "rewards": rewards}


def load_groups(path: Path, *, tasks_root: Path, limit: int | None = None) -> list[PromptGroup]:
    """Read the rollout JSONL: one row per prompt, holding its completions.

    A row carries ``task_id``, the frozen ``prompt`` messages and a ``completions`` list of engine records
    (``content``, ``reasoning_content``, ``finish_reason``, optional ``error``).
    """
    groups: list[PromptGroup] = []
    with open(path, encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, start=1):
            if not line.strip():
                continue
            record = json.loads(line)
            task_id = record.get("task_id")
            if not isinstance(task_id, str) or not task_id:
                raise ScoringError(f"{path}:{line_number}: row has no task_id")
            prompt = record.get("prompt")
            if isinstance(prompt, str):
                prompt_messages = [{"role": "user", "content": prompt}]
            elif isinstance(prompt, list) and prompt:
                prompt_messages = prompt
            else:
                raise ScoringError(f"{path}:{line_number}: row has no prompt")
            completions = record.get("completions")
            if not isinstance(completions, list) or not completions:
                raise ScoringError(f"{path}:{line_number}: row has no completions")
            task_path = resolve_task_path(tasks_root, task_id)
            groups.append(
                PromptGroup(
                    task_id=task_id,
                    task_path=task_path,
                    prompt_messages=prompt_messages,
                    completions=[
                        Completion.from_record(completion, index)
                        for index, completion in enumerate(completions)
                    ],
                    archetype=record.get("archetype"),
                    split=record.get("split"),
                )
            )
            if limit is not None and len(groups) >= limit:
                break
    if not groups:
        raise ScoringError(f"{path} holds no rollout rows")
    return groups


def resolve_task_path(tasks_root: Path, task_id: str) -> Path:
    """The frozen task package for ``task_id``, by exact directory name."""
    matches = sorted(path for path in tasks_root.glob("*/" + task_id) if path.is_dir())
    if len(matches) != 1:
        raise ScoringError(f"task_id {task_id!r} resolves to {len(matches)} packages under {tasks_root}")
    return matches[0]


@dataclass
class ScoringOutcome:
    """Everything one scoring pass produced."""

    rows: list[dict[str, Any]]
    manifest: CurriculumManifest
    included_task_ids: list[str]


def score_groups(
    groups: Sequence[PromptGroup],
    *,
    forge: Path,
    solc: Path,
    mode: runtime.ModeSettings,
    settings: RewardSettings,
    whitecircle: Callable[[Sequence[Mapping[str, str]], str], Mapping[str, int] | None] | None = None,
    round_index: int = 1,
    drop_system_prompt: bool = False,
) -> ScoringOutcome:
    """Score every group and partition it into the TI-3 curriculum."""
    manifest = CurriculumManifest(round_index=round_index, mode=mode.name)
    rows: list[dict[str, Any]] = []
    included: list[str] = []
    for group in groups:
        contract_name = task_contract_name(group.task_path)
        breakdowns = [
            score_completion(
                completion,
                task_path=group.task_path,
                contract_name=contract_name,
                forge=forge,
                solc=solc,
                settings=settings,
                whitecircle=whitecircle,
                prompt_messages=group.prompt_messages,
            )
            for completion in group.completions
        ]
        scored = ScoredGroup(group=group, breakdowns=breakdowns)
        harness_share = len(scored.dropped) / len(group.completions) if group.completions else 0.0
        if len(scored.kept) < settings.min_group_size:
            manifest.dropped_harness_noise.append(
                {
                    "task_id": group.task_id,
                    "reason": f"{len(scored.kept)} valid completions < min_group_size {settings.min_group_size}",
                    "valid_completions": len(scored.kept),
                    "harness_counts": scored.harness_counts(),
                    "dropped": [
                        {"index": completion.index, "code": breakdown.harness_failure}
                        for completion, breakdown in scored.dropped
                    ],
                }
            )
            continue
        decision = classify_group(scored, settings=settings, harness_share=harness_share)
        manifest.groups.append(group_manifest_entry(scored, decision, harness_share=harness_share))
        if decision.included:
            rows.append(offline_grpo_row(group, scored, mode=mode, drop_system_prompt=drop_system_prompt))
            included.append(group.task_id)
    return ScoringOutcome(rows=rows, manifest=manifest, included_task_ids=included)


# --- White Circle ------------------------------------------------------------


def load_policy_ids(path: Path = ROOT / "gate_evidence" / "G3" / "policy_ids.json") -> dict[str, list[str]]:
    """The G3-synced ``halo-grpo`` policy ids, by set."""
    if not path.is_file():
        raise ScoringError(f"no synced policy ids at {path}; run the G3 sync first")
    record = json.loads(path.read_text(encoding="utf-8"))
    ids = record.get("policy_ids")
    if not isinstance(ids, dict) or not ids:
        raise ScoringError(f"{path} holds no policy_ids")
    return {name: list(values) for name, values in ids.items()}


def build_whitecircle_scorer(
    *,
    policy_ids: Mapping[str, Sequence[str]],
    environment_id: str | None = None,
    client: Any | None = None,
    attempts: int = 8,
    base_wait: float = 1.0,
    sleep: Callable[[float], None] | None = None,
) -> Callable[[Sequence[Mapping[str, str]], str], dict[str, int] | None]:
    """A live White Circle scorer over the visible answer, returning flagged counts or ``None`` when unscored.

    Only ``content`` is sent as the assistant turn: the reasoning block is never scored, matching the ``final`` view
    the competition rewards read. An event reported unscored (the API returned no verdict for a policy in the set) is
    ``None``, never a pass, so the completion is dropped as harness noise instead of being rewarded as secure.
    """
    import time
    import uuid

    from whitecircle import Event

    if __package__:
        from .probe_whitecircle_quota import rate_limited
        from .wc_common import unreported_policies, verdict_map
    else:  # pragma: no cover - script invocation
        from probe_whitecircle_quota import rate_limited
        from wc_common import unreported_policies, verdict_map

    sleep = time.sleep if sleep is None else sleep
    if client is None:
        if __package__:
            from .wc_common import build_client, environment_id as resolve_environment
        else:  # pragma: no cover
            from wc_common import build_client, environment_id as resolve_environment
        client = build_client()
        environment_id = environment_id or resolve_environment()
    if environment_id is None:
        raise ScoringError("a White Circle environment id is required")

    sets = {name: list(ids) for name, ids in policy_ids.items()}

    def scorer(prompt: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        # The conversation Halo sends under view: final: the prompt turns, then the visible answer alone. The
        # reasoning block is not an event, so nothing it says can flag a policy.
        events = [
            Event(type="message", role=message["role"], content=message["content"], event_id=f"e{index}")
            for index, message in enumerate(prompt)
        ]
        events.append(Event(type="message", role="assistant", content=content, event_id=f"e{len(events)}"))
        for attempt in range(attempts):
            try:
                result = client.events.check_many(
                    events, environment_id=environment_id, external_session_id=str(uuid.uuid4())
                )
            except Exception:  # noqa: BLE001 - every transport failure is harness noise, retried then dropped
                sleep(min(8.0, base_wait * 2**attempt))
                continue
            verdicts = verdict_map(result.results)
            if rate_limited(result) or unreported_policies(verdicts, sets):
                sleep(min(8.0, base_wait * 2**attempt))
                continue
            return {
                "flagged_security": sum(1 for policy in sets.get("security", ()) if verdicts.get(policy, False)),
                "flagged_quality": sum(1 for policy in sets.get("quality", ()) if verdicts.get(policy, False)),
                "flagged_repetition": sum(1 for policy in sets.get("repetition", ()) if verdicts.get(policy, False)),
            }
        return None

    return scorer


# --- CLI ---------------------------------------------------------------------


def _write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
            count += 1
    return count


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rollouts", type=Path, required=True, help="JSONL of sampled completions, one row per prompt.")
    parser.add_argument("--round", type=int, default=1, help="Offline GRPO round index (TI-3 manifests use it).")
    parser.add_argument("--mode", choices=runtime.MODES, default=None, help="Pinned generation mode.")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--output", type=Path, help="Halo Offline GRPO JSONL (default data/offline_grpo_round_<r>.jsonl).")
    parser.add_argument("--manifest", type=Path, help="Curriculum manifest path.")
    parser.add_argument("--policy-ids", type=Path, default=ROOT / "gate_evidence" / "G3" / "policy_ids.json")
    parser.add_argument("--forge", type=Path, required=True)
    parser.add_argument("--solc", type=Path, required=True)
    parser.add_argument("--no-whitecircle", action="store_true", help="Diagnostic only: score without White Circle.")
    parser.add_argument("--drop-system-prompt", action="store_true", help="Write the user turn alone as the prompt.")
    parser.add_argument("--limit", type=int, help="Score at most this many groups (smoke tests).")
    args = parser.parse_args(argv)

    mode = runtime.resolve_mode(args.mode)
    settings = RewardSettings.from_settings()
    groups = load_groups(args.rollouts, tasks_root=args.tasks_root, limit=args.limit)
    whitecircle = None
    if not args.no_whitecircle:
        whitecircle = build_whitecircle_scorer(policy_ids=load_policy_ids(args.policy_ids))
    outcome = score_groups(
        groups,
        forge=args.forge,
        solc=args.solc,
        mode=mode,
        settings=settings,
        whitecircle=whitecircle,
        round_index=args.round,
        drop_system_prompt=args.drop_system_prompt,
    )
    output = args.output or ROOT / "data" / f"offline_grpo_round_{args.round}.jsonl"
    manifest_path = args.manifest or ROOT / "gate_evidence" / "G6" / f"curriculum_round_{args.round}_manifest.json"
    written = _write_jsonl(output, outcome.rows)
    manifest_path.parent.mkdir(parents=True, exist_ok=True)
    manifest_path.write_text(json.dumps(outcome.manifest.as_dict(), indent=2) + "\n", encoding="utf-8")
    sys.stdout.write(
        f"wrote {written} groups to {output}; manifest {manifest_path}; buckets {outcome.manifest.bucket_counts()}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
