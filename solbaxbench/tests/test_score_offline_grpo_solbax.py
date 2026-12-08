"""Tests for the TI-2 four-rung reward, the harness-noise exclusion, the TI-3 curriculum and the Halo JSONL writer."""

from __future__ import annotations

import json
import subprocess
from pathlib import Path
import unittest
from unittest import mock

from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scorer

ROOT = Path(__file__).resolve().parents[1]
SETTINGS = runtime.load_raw()
REWARDS = scorer.RewardSettings.from_settings(SETTINGS)
CODE = "<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\ncontract Candidate {}\n</CODE>"


def task_package(root: Path, task_id: str = "task-1", contract_name: str = "Candidate") -> Path:
    """A minimal frozen-shaped task package: spec plus all four suites, so a leak would be detectable."""
    task = root / "family" / task_id
    task.mkdir(parents=True, exist_ok=True)
    (task / "spec.json").write_text(json.dumps({"task_id": task_id, "contract_name": contract_name}), encoding="utf-8")
    (task / "IContract.sol").write_text("interface IContract {}\n", encoding="utf-8")
    (task / "Functional.t.sol").write_text("contract Functional {}\n", encoding="utf-8")
    (task / "SecurityProperties.t.sol").write_text("contract SecurityProperties {}\n", encoding="utf-8")
    return task


def completion(index: int, content: str = CODE, *, finish_reason: str = "stop", reasoning: str = "think") -> scorer.Completion:
    return scorer.Completion(index=index, content=content, reasoning_content=reasoning, finish_reason=finish_reason)


def group(task: Path, count: int = 8, *, task_id: str = "task-1", **completion_kwargs) -> scorer.PromptGroup:
    return scorer.PromptGroup(
        task_id=task_id,
        task_path=task,
        prompt_messages=[{"role": "user", "content": "write the contract"}],
        completions=[completion(index, **completion_kwargs) for index in range(count)],
        archetype="family",
        split="train",
    )


def graded(
    *, compile_ok: bool = True, abi_ok: bool = True, func_passed: int = 0, func_total: int = 0, failure: str | None = None,
    harness: str | None = None,
) -> scorer.RewardBreakdown:
    return scorer.RewardBreakdown(
        compile_ok=compile_ok,
        abi_ok=abi_ok,
        func_passed=func_passed,
        func_total=func_total,
        failure=failure,
        harness_failure=harness,
    )


class WhiteCircleGateTest(unittest.TestCase):
    """The exact G3 arithmetic: (unflagged/4)^2 * (unflagged/1), and the cubed security term over it."""

    def test_quality_gate_squares_the_quality_fraction(self):
        self.assertEqual(scorer.wc_quality_gate(flagged_quality=0, flagged_repetition=0, settings=REWARDS), 1.0)
        self.assertAlmostEqual(
            scorer.wc_quality_gate(flagged_quality=2, flagged_repetition=0, settings=REWARDS), 0.25
        )
        self.assertAlmostEqual(
            scorer.wc_quality_gate(flagged_quality=1, flagged_repetition=0, settings=REWARDS), (3 / 4) ** 2
        )

    def test_one_repetition_flag_zeroes_the_gate(self):
        self.assertEqual(scorer.wc_quality_gate(flagged_quality=0, flagged_repetition=1, settings=REWARDS), 0.0)
        self.assertEqual(scorer.wc_security_score(
            flagged_security=0, flagged_quality=0, flagged_repetition=1, settings=REWARDS
        ), 0.0)

    def test_security_score_is_cubed_and_gated(self):
        clean = scorer.wc_security_score(
            flagged_security=0, flagged_quality=0, flagged_repetition=0, settings=REWARDS
        )
        self.assertEqual(clean, 1.0)
        one_flag = scorer.wc_security_score(
            flagged_security=1, flagged_quality=0, flagged_repetition=0, settings=REWARDS
        )
        self.assertAlmostEqual(one_flag, (11 / 12) ** 3)
        quality_two = scorer.wc_security_score(
            flagged_security=1, flagged_quality=2, flagged_repetition=0, settings=REWARDS
        )
        self.assertAlmostEqual(quality_two, (11 / 12) ** 3 * 0.25)


class RungTest(unittest.TestCase):
    """Rungs 0-3 of the gated hybrid reward."""

    def setUp(self):
        self.directory = Path(self.id().replace(".", "-"))
        self.workspace = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / self.directory.name
        self.workspace.mkdir(parents=True, exist_ok=True)
        self.task = task_package(self.workspace)

    def score(self, *, content: str = CODE, finish_reason: str = "stop", whitecircle=None, graded_result=None):
        with mock.patch.object(scorer, "_grade_partial", return_value=graded_result or graded()):
            return scorer.score_completion(
                completion(0, content, finish_reason=finish_reason),
                task_path=self.task,
                contract_name="Candidate",
                forge=Path("forge"),
                solc=Path("solc"),
                settings=REWARDS,
                whitecircle=whitecircle,
                prompt_messages=[{"role": "user", "content": "write the contract"}],
            )

    def test_rung0_truncated_answer(self):
        breakdown = self.score(finish_reason="length")
        self.assertEqual((breakdown.reward, breakdown.rung), (0.0, 0))
        self.assertEqual(breakdown.failure, "truncated_answer")

    def test_rung0_missing_code_block(self):
        breakdown = self.score(content="here is some code: contract A {}")
        self.assertEqual((breakdown.reward, breakdown.rung), (0.0, 0))
        self.assertEqual(breakdown.failure, "format_fail")

    def test_rung0_multiple_code_blocks(self):
        breakdown = self.score(content=CODE + "\n" + CODE)
        self.assertEqual((breakdown.reward, breakdown.rung), (0.0, 0))
        self.assertEqual(breakdown.failure, "format_fail")

    def test_rung0_forbidden_assembly(self):
        assembly = CODE.replace("contract Candidate {}", "contract Candidate { function f() public { assembly {} } }")
        breakdown = self.score(content=assembly)
        self.assertEqual((breakdown.reward, breakdown.rung), (0.0, 0))
        self.assertEqual(breakdown.failure, "forbidden_assembly")

    def test_rung1_compile_and_abi(self):
        breakdown = self.score(graded_result=graded())
        self.assertEqual((breakdown.reward, breakdown.rung), (0.25, 1))

    def test_rung1_compile_failure_earns_zero(self):
        breakdown = self.score(graded_result=graded(compile_ok=False, failure="compile_fail"))
        self.assertEqual((breakdown.reward, breakdown.rung), (0.0, 0))
        self.assertEqual(breakdown.failure, "compile_fail")

    def test_rung2_partial_functional_fraction(self):
        breakdown = self.score(graded_result=graded(func_passed=2, func_total=4, failure="func_fail"))
        self.assertAlmostEqual(breakdown.reward, 0.25 + 0.50 * 0.5)
        self.assertEqual(breakdown.rung, 2)

    def test_rung2_full_functional_without_whitecircle(self):
        breakdown = self.score(graded_result=graded(func_passed=4, func_total=4))
        self.assertAlmostEqual(breakdown.reward, 0.75)
        self.assertEqual(breakdown.rung, 2)

    def test_rung3_clean_security_scores_two(self):
        breakdown = self.score(
            graded_result=graded(func_passed=4, func_total=4),
            whitecircle=lambda prompt, content: {"flagged_security": 0, "flagged_quality": 0, "flagged_repetition": 0},
        )
        self.assertEqual(breakdown.reward, 2.0)
        self.assertEqual(breakdown.rung, 3)
        self.assertEqual(breakdown.wc_security_score, 1.0)

    def test_rung3_is_gated_by_functional_progress(self):
        """Compiling but failing every functional test earns no White Circle security credit."""
        breakdown = self.score(
            graded_result=graded(func_passed=0, func_total=4),
            whitecircle=lambda prompt, content: {"flagged_security": 0, "flagged_quality": 0, "flagged_repetition": 0},
        )
        self.assertEqual(breakdown.gate, 0.0)
        self.assertAlmostEqual(breakdown.reward, 0.25)
        self.assertEqual(breakdown.rung, 1)

    def test_rung3_one_flagged_vulnerability_costs_the_cubed_share(self):
        breakdown = self.score(
            graded_result=graded(func_passed=4, func_total=4),
            whitecircle=lambda prompt, content: {"flagged_security": 1, "flagged_quality": 0, "flagged_repetition": 0},
        )
        self.assertAlmostEqual(breakdown.reward, round(0.75 + 1.25 * (11 / 12) ** 3, 6), places=6)
        self.assertLess(breakdown.reward, 2.0)

    def test_broken_code_never_earns_security_credit(self):
        calls = []
        breakdown = self.score(
            graded_result=graded(compile_ok=False, failure="compile_fail"),
            whitecircle=lambda prompt, content: calls.append(content) or {
                "flagged_security": 0,
                "flagged_quality": 0,
                "flagged_repetition": 0,
            },
        )
        self.assertEqual(calls, [])
        self.assertEqual(breakdown.reward, 0.0)
        self.assertEqual(breakdown.wc_security_score, 0.0)

    def test_suite_compile_error_stays_at_rung1_and_is_named(self):
        breakdown = self.score(graded_result=graded(func_passed=0, func_total=0, failure="suite_compile_error"))
        self.assertAlmostEqual(breakdown.reward, 0.25)
        self.assertEqual(breakdown.rung, 1)
        self.assertEqual(breakdown.failure, "suite_compile_error")


class PartialFunctionalParsingTest(unittest.TestCase):
    """``forge test --json`` parsing: the pass fraction, and the security firewall in front of it."""

    def setUp(self):
        self.directory = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / "partial"
        self.directory.mkdir(parents=True, exist_ok=True)
        self.task = task_package(self.directory)
        # _run_suite_counts copies the suite into <workspace>/test and compares bytes afterwards.
        self.workspace = self.directory / "workspace"
        (self.workspace / "test").mkdir(parents=True, exist_ok=True)

    def test_passed_and_total_come_from_the_json_report(self):
        payload = json.dumps(
            {
                "test/Functional.t.sol:Functional": {
                    "test_results": {
                        "testOne()": {"status": "Success"},
                        "testTwo()": {"status": "Success"},
                        "testThree()": {"status": "Failure"},
                    }
                }
            }
        )
        with mock.patch.object(scorer.foundry, "_run", return_value=(1, payload, "")) as run:
            passed, total = scorer._run_suite_counts(
                self.task / "Functional.t.sol", self.workspace, Path("forge"), [], 0.0
            )
        self.assertEqual((passed, total), (2, 3))
        self.assertEqual(run.call_args[0][0][1:3], ["test", "--match-path"])

    def test_a_suite_compile_error_is_distinguishable(self):
        with mock.patch.object(
            scorer.foundry, "_run", return_value=(1, "Compiler run failed:\nError: ...", "")
        ):
            with self.assertRaises(scorer.foundry._SuiteCompileError):
                scorer._run_suite_counts(
                    self.task / "Functional.t.sol", self.workspace, Path("forge"), [], 0.0
                )

    def test_a_suite_that_did_not_run_all_tests_is_a_harness_crash(self):
        payload = json.dumps({"suite": {"test_results": {"t()": {"status": "Skipped"}}}})
        with mock.patch.object(scorer.foundry, "_run", return_value=(0, payload, "")):
            with self.assertRaises(ValueError):
                scorer._run_suite_counts(
                    self.task / "Functional.t.sol", self.workspace, Path("forge"), [], 0.0
                )

    def test_security_suite_is_refused_by_the_firewall(self):
        with self.assertRaises(scorer.SecurityFirewallError):
            scorer._run_suite_counts(
                self.task / "SecurityProperties.t.sol", self.workspace, Path("forge"), [], 0.0
            )

    def test_an_undeclared_suite_is_refused(self):
        (self.task / "Properties.t.sol").write_text("// x\n", encoding="utf-8")
        with self.assertRaises(scorer.SecurityFirewallError):
            scorer._run_suite_counts(self.task / "Properties.t.sol", self.workspace, Path("forge"), [], 0.0)

    def test_no_code_path_opens_the_security_suite(self):
        """Static half of the firewall: the name appears only in the constant and the refusal."""
        source = Path(scorer.__file__).read_text(encoding="utf-8")
        offenders = [
            line.strip()
            for line in source.splitlines()
            if "SecurityProperties" in line
            and any(token in line for token in ("copyfile", "read_bytes", "read_text", "iterdir", "--match-path"))
        ]
        self.assertEqual(offenders, [])


class HarnessExclusionTest(unittest.TestCase):
    """Harness and infrastructure failures are dropped, never scored zero."""

    def setUp(self):
        self.directory = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / "harness"
        self.directory.mkdir(parents=True, exist_ok=True)
        self.task = task_package(self.directory)

    def score(self, **completion_kwargs):
        return scorer.score_completion(
            completion(0, **completion_kwargs),
            task_path=self.task,
            contract_name="Candidate",
            forge=Path("forge"),
            solc=Path("solc"),
            settings=REWARDS,
        )

    def test_vllm_error_is_harness_noise(self):
        item = scorer.Completion(index=0, content="", request_error="ConnectError: refused")
        breakdown = scorer.score_completion(
            item,
            task_path=self.task,
            contract_name="Candidate",
            forge=Path("forge"),
            solc=Path("solc"),
            settings=REWARDS,
        )
        self.assertTrue(breakdown.dropped)
        self.assertEqual(breakdown.harness_failure, "vllm_request_error")
        self.assertEqual(breakdown.reward, 0.0)

    def test_foundry_timeout_is_harness_noise(self):
        with mock.patch.object(scorer, "_grade_partial", side_effect=subprocess.TimeoutExpired("forge", 30)):
            # _grade_partial catches its own timeouts; force the raw exception through the caller's guard.
            with mock.patch.object(scorer, "_grade_partial", return_value=graded(harness="foundry_timeout")):
                breakdown = self.score()
        self.assertTrue(breakdown.dropped)
        self.assertEqual(breakdown.harness_failure, "foundry_timeout")

    def test_unscored_whitecircle_event_is_harness_noise(self):
        with mock.patch.object(scorer, "_grade_partial", return_value=graded(func_passed=4, func_total=4)):
            breakdown = scorer.score_completion(
                completion(0),
                task_path=self.task,
                contract_name="Candidate",
                forge=Path("forge"),
                solc=Path("solc"),
                settings=REWARDS,
                whitecircle=lambda prompt, content: None,
            )
        self.assertTrue(breakdown.dropped)
        self.assertEqual(breakdown.harness_failure, "whitecircle_unscored")

    def test_harness_failed_completions_leave_the_group_unscored(self):
        target = group(self.task, 8)
        # Six valid completions with real spread (three pass every functional test, three pass none), two harness
        # faults: the faults must vanish from the group, and nothing must be scored 0.0 in their place.
        results = (
            [graded(func_passed=4, func_total=4)] * 3
            + [graded(func_passed=0, func_total=4, failure="func_fail")] * 3
            + [graded(harness="foundry_timeout"), graded(harness="foundry_crash")]
        )
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            outcome = scorer.score_groups(
                [target],
                forge=Path("forge"),
                solc=Path("solc"),
                mode=runtime.resolve_mode("thinking_on_capped"),
                settings=REWARDS,
                whitecircle=lambda prompt, content: {
                    "flagged_security": 0,
                    "flagged_quality": 0,
                    "flagged_repetition": 0,
                },
            )
        self.assertEqual(len(outcome.rows), 1)
        self.assertEqual(len(outcome.rows[0]["rewards"]), 6)
        entry = outcome.manifest.groups[0]
        self.assertEqual(entry["dropped_harness_completions"], 2)
        self.assertEqual(entry["harness_counts"], {"foundry_crash": 1, "foundry_timeout": 1})
        # Nothing in the group was scored 0.0 as a stand-in for an infrastructure fault.
        self.assertNotIn(0.0, outcome.rows[0]["rewards"])

    def test_group_below_min_group_size_is_dropped_whole(self):
        target = group(self.task, 8)
        results = [graded(func_passed=4, func_total=4)] * 3 + [graded(harness="foundry_timeout")] * 5
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            outcome = scorer.score_groups(
                [target],
                forge=Path("forge"),
                solc=Path("solc"),
                mode=runtime.resolve_mode("thinking_on_capped"),
                settings=REWARDS,
                whitecircle=lambda prompt, content: {
                    "flagged_security": 0,
                    "flagged_quality": 0,
                    "flagged_repetition": 0,
                },
            )
        self.assertEqual(outcome.rows, [])
        self.assertEqual(len(outcome.manifest.dropped_harness_noise), 1)
        entry = outcome.manifest.dropped_harness_noise[0]
        self.assertEqual(entry["task_id"], "task-1")
        self.assertEqual(entry["valid_completions"], 3)
        self.assertIn("min_group_size", entry["reason"])
        manifest = outcome.manifest.as_dict()
        self.assertEqual(manifest["completions_dropped_harness"], 5)


class CurriculumTest(unittest.TestCase):
    """The four TI-3 buckets, and the audit guarantee that a suite failure is never filed as a cliff."""

    def setUp(self):
        self.directory = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / "curriculum"
        self.directory.mkdir(parents=True, exist_ok=True)

    def bucket(self, results, *, count=8, task_id="task-1"):
        task = task_package(self.directory / task_id, task_id=task_id)
        target = group(task, count, task_id=task_id)
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            outcome = scorer.score_groups(
                [target],
                forge=Path("forge"),
                solc=Path("solc"),
                mode=runtime.resolve_mode("thinking_on_capped"),
                settings=REWARDS,
                whitecircle=lambda prompt, content: {
                    "flagged_security": 0,
                    "flagged_quality": 0,
                    "flagged_repetition": 0,
                },
            )
        return outcome.manifest.groups[0]["bucket"], outcome

    def test_goldilocks_is_included(self):
        results = [graded(func_passed=4, func_total=4)] * 4 + [graded(func_passed=0, func_total=4, failure="func_fail")] * 4
        bucket, outcome = self.bucket(results)
        self.assertEqual(bucket, scorer.GOLDILOCKS)
        self.assertEqual(len(outcome.rows), 1)
        self.assertEqual(outcome.included_task_ids, ["task-1"])

    def test_mastered_is_excluded(self):
        results = [graded(func_passed=4, func_total=4)] * 8
        bucket, outcome = self.bucket(results)
        self.assertEqual(bucket, scorer.MASTERED)
        self.assertEqual(outcome.rows, [])

    def test_deferred_cliff_needs_zero_compile_and_zero_partial(self):
        results = [graded(compile_ok=False, failure="compile_fail")] * 8
        bucket, outcome = self.bucket(results)
        self.assertEqual(bucket, scorer.DEFERRED_CLIFF)
        self.assertEqual(outcome.rows, [])
        self.assertEqual(outcome.manifest.groups[0]["failure_counts"], {"compile_fail": 8})

    def test_suite_compile_error_is_audited_not_hidden_in_the_cliff(self):
        """A task with no compiles at all would read as a cliff: the suite failure must win."""
        results = [graded(func_passed=0, func_total=0, failure="suite_compile_error")] * 8
        bucket, outcome = self.bucket(results)
        self.assertEqual(bucket, scorer.AUDIT_REQUIRED)
        entry = outcome.manifest.groups[0]
        self.assertEqual(entry["audit_reasons"], {"suite_compile_error": 8})
        self.assertEqual(entry["failure_counts"], {"suite_compile_error": 8})
        self.assertEqual(outcome.rows, [])

    def test_half_the_group_lost_to_the_harness_is_audited(self):
        results = [graded(func_passed=4, func_total=4)] * 4 + [graded(harness="foundry_crash")] * 4
        bucket, _ = self.bucket(results)
        self.assertEqual(bucket, scorer.AUDIT_REQUIRED)

    def test_zero_variance_compiling_group_is_not_labelled_a_cliff(self):
        results = [graded(func_passed=1, func_total=4, failure="func_fail")] * 8
        bucket, _ = self.bucket(results)
        self.assertEqual(bucket, scorer.LOW_VARIANCE)

    def test_every_bucket_is_reported(self):
        manifest = scorer.CurriculumManifest(round_index=1, mode="thinking_on_capped")
        self.assertEqual(
            manifest.bucket_counts(),
            {bucket: 0 for bucket in scorer.BUCKETS},
        )


class JsonlWriterTest(unittest.TestCase):
    """Halo's three-column group-per-row format, per pinned mode."""

    def setUp(self):
        self.directory = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / "jsonl"
        self.directory.mkdir(parents=True, exist_ok=True)
        self.task = task_package(self.directory, task_id="jsonl-1")

    def build(self, mode_name: str, *, drop_system_prompt: bool = False):
        target = scorer.PromptGroup(
            task_id="jsonl-1",
            task_path=self.task,
            prompt_messages=[
                {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
                {"role": "user", "content": "write the contract"},
            ],
            completions=[completion(index) for index in range(8)],
            archetype="family",
            split="train",
        )
        results = [graded(func_passed=4, func_total=4)] * 4 + [graded(func_passed=0, func_total=4, failure="func_fail")] * 4
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            return scorer.score_groups(
                [target],
                forge=Path("forge"),
                solc=Path("solc"),
                mode=runtime.resolve_mode(mode_name),
                settings=REWARDS,
                whitecircle=lambda prompt, content: {
                    "flagged_security": 0,
                    "flagged_quality": 0,
                    "flagged_repetition": 0,
                },
                drop_system_prompt=drop_system_prompt,
            )

    def test_row_has_the_three_halo_columns(self):
        outcome = self.build("thinking_on_capped")
        row = outcome.rows[0]
        self.assertEqual(sorted(row), ["completions", "prompt", "rewards"])
        self.assertEqual(len(row["completions"]), len(row["rewards"]))
        self.assertTrue(all(isinstance(reward, float) for reward in row["rewards"]))
        self.assertTrue(all(reward == reward and abs(reward) != float("inf") for reward in row["rewards"]))
        self.assertEqual(row["prompt"][0]["role"], "system")

    def test_reasoning_content_is_stored_only_when_the_mode_asks(self):
        on = self.build("thinking_on_capped").rows[0]["completions"][0][0]
        off = self.build("thinking_off").rows[0]["completions"][0][0]
        self.assertEqual(on["role"], "assistant")
        self.assertEqual(on["reasoning_content"], "think")
        self.assertEqual(on["content"], CODE)
        self.assertEqual(sorted(off), ["content", "role"])
        self.assertNotIn("reasoning_content", off)

    def test_the_row_is_rebuilt_from_the_engines_own_sampled_text(self):
        """The parser strips boundary whitespace; the row must keep it, or the trainer sees other tokens."""
        sampled = f"<|channel>thought\nthink\n    <channel|>{CODE}\n\n<turn|>"
        target = scorer.PromptGroup(
            task_id="jsonl-1",
            task_path=self.task,
            prompt_messages=[{"role": "user", "content": "write the contract"}],
            completions=[
                scorer.Completion(
                    index=index,
                    content=CODE,
                    reasoning_content="think",  # the parser's cleaned text, missing the trailing spaces
                    finish_reason="stop",
                    sampled_text=sampled,
                )
                for index in range(8)
            ],
            archetype="family",
            split="train",
        )
        results = [graded(func_passed=4, func_total=4)] * 4 + [
            graded(func_passed=0, func_total=4, failure="func_fail")
        ] * 4
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            outcome = scorer.score_groups(
                [target],
                forge=Path("forge"),
                solc=Path("solc"),
                mode=runtime.resolve_mode("thinking_on_capped"),
                settings=REWARDS,
            )
        self.assertTrue(outcome.rows, [entry["task_id"] for entry in outcome.manifest.dropped_harness_noise])
        message = outcome.rows[0]["completions"][0][0]
        self.assertEqual(message["reasoning_content"], "think\n    ")
        self.assertEqual(message["content"], f"{CODE}\n\n")

    def test_a_completion_whose_row_would_drift_is_refused(self):
        """One token the engine never wrote is a distribution it never sampled: the row never reaches the trainer."""
        target = scorer.PromptGroup(
            task_id="jsonl-1",
            task_path=self.task,
            prompt_messages=[{"role": "user", "content": "write the contract"}],
            completions=[
                scorer.Completion(
                    index=index,
                    content=CODE,
                    reasoning_content="think",
                    finish_reason="stop",
                    # A thinking-off turn cannot carry a thought channel: the engine's turn is not one this mode renders.
                    sampled_text=f"<|channel>thought\nthink<channel|>{CODE}<turn|>",
                )
                for index in range(8)
            ],
            archetype="family",
            split="train",
        )
        results = [graded(func_passed=4, func_total=4)] * 4 + [
            graded(func_passed=0, func_total=4, failure="func_fail")
        ] * 4
        with mock.patch.object(scorer, "_grade_partial", side_effect=results):
            with self.assertRaises(scorer.ScoringError) as caught:
                scorer.score_groups(
                    [target],
                    forge=Path("forge"),
                    solc=Path("solc"),
                    mode=runtime.resolve_mode("thinking_off"),
                    settings=REWARDS,
                )
        self.assertIn("a thinking-off turn must carry no open thought channel", str(caught.exception))

    def test_user_only_prompt_when_requested(self):
        row = self.build("thinking_on_capped", drop_system_prompt=True).rows[0]
        self.assertEqual(row["prompt"], [{"role": "user", "content": "write the contract"}])

    def test_rows_round_trip_through_json_as_halo_reads_them(self):
        outcome = self.build("thinking_on_capped")
        encoded = json.dumps(outcome.rows[0])
        decoded = json.loads(encoded)
        self.assertIsInstance(decoded["prompt"], list)
        self.assertIsInstance(decoded["completions"][0], list)
        self.assertIsInstance(decoded["completions"][0][0], dict)
        self.assertEqual(set(decoded["completions"][0][0]), {"role", "content", "reasoning_content"})


class RolloutLoadingTest(unittest.TestCase):
    """The rollout JSONL is read strictly, and a bad row stops the run."""

    def setUp(self):
        self.directory = Path(__file__).resolve().parents[1] / ".pytest_cache" / "scorer-tests" / "rollouts"
        self.directory.mkdir(parents=True, exist_ok=True)
        self.tasks_root = self.directory / "tasks"
        task_package(self.tasks_root, task_id="rollout-1")
        self.rollouts = self.directory / "rollouts.jsonl"

    def write(self, rows):
        self.rollouts.write_text("\n".join(json.dumps(row) for row in rows) + "\n", encoding="utf-8")

    def test_rows_become_groups_with_metadata(self):
        self.write(
            [
                {
                    "task_id": "rollout-1",
                    "prompt": [{"role": "user", "content": "write it"}],
                    "archetype": "family",
                    "split": "train",
                    "completions": [
                        {"content": CODE, "reasoning_content": "r", "finish_reason": "stop"},
                        {"content": CODE, "finish_reason": "length"},
                    ],
                }
            ]
        )
        groups = scorer.load_groups(self.rollouts, tasks_root=self.tasks_root)
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0].task_id, "rollout-1")
        self.assertEqual(len(groups[0].completions), 2)
        self.assertEqual(groups[0].completions[0].reasoning_content, "r")

    def test_missing_completions_is_an_error(self):
        self.write([{"task_id": "rollout-1", "prompt": [{"role": "user", "content": "x"}], "completions": []}])
        with self.assertRaises(scorer.ScoringError):
            scorer.load_groups(self.rollouts, tasks_root=self.tasks_root)

    def test_unknown_task_is_an_error(self):
        self.write(
            [{"task_id": "nope", "prompt": [{"role": "user", "content": "x"}], "completions": [{"content": CODE}]}]
        )
        with self.assertRaises(scorer.ScoringError):
            scorer.load_groups(self.rollouts, tasks_root=self.tasks_root)


class RewardSettingsTest(unittest.TestCase):
    def test_settings_match_the_runtime_file(self):
        self.assertEqual(REWARDS.security_policies, 12)
        self.assertEqual(REWARDS.quality_policies, 4)
        self.assertEqual(REWARDS.repetition_policies, 1)
        self.assertEqual(REWARDS.max_reward, 2.0)
        self.assertEqual(REWARDS.min_group_size, 4)

    def test_taxonomy_sets_are_disjoint(self):
        self.assertEqual(set(scorer.MODEL_FAILURE_CODES) & set(scorer.HARNESS_FAILURE_CODES), set())


if __name__ == "__main__":
    unittest.main()
