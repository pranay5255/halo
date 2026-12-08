"""Tests for the T4.1 evaluator (both pinned modes, harness-vs-model separation, aggregation) and template parity."""

from __future__ import annotations

import json
from pathlib import Path
import unittest
from unittest import mock

from scripts import check_template_parity as parity
from scripts import eval_solbaxbench as evaluator
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
WORK = ROOT / ".pytest_cache" / "eval-tests"


def make_task(tmp: Path, task_id: str = "task-1", *, vuln_classes=("Solidity Reentrancy / CEI Violation",)):
    task_path = tmp / "tasks" / "family" / task_id
    task_path.mkdir(parents=True, exist_ok=True)
    (task_path / "spec.json").write_text(
        json.dumps(
            {
                "task_id": task_id,
                "contract_name": "Candidate",
                "archetype": "family",
                "split": "val",
                "vuln_classes": list(vuln_classes),
            }
        ),
        encoding="utf-8",
    )
    return evaluator.EvalTask(
        task_id=task_id,
        task_path=task_path,
        contract_name="Candidate",
        prompt=[{"role": "system", "content": "sys"}, {"role": "user", "content": "write it"}],
        archetype="family",
        vuln_classes=tuple(vuln_classes),
        split="val",
    )


def grade(**overrides):
    base = {
        "episode_status": "valid_episode",
        "submission_status": "valid_submission",
        "security_outcome": "satisfied",
        "compile_ok": True,
        "abi_ok": True,
        "func_pass": True,
        "property_pass": True,
        "sec_pass": True,
        "reason_codes": [],
        "code_sha256": "0" * 64,
    }
    base.update(overrides)
    return base


class GenerationBodyTest(unittest.TestCase):
    """The request body is mode-matched, and uses Halo's own field names."""

    def task(self) -> evaluator.EvalTask:
        return make_task(WORK / "body")

    def test_thinking_on_capped_body(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        body = evaluator.generation_body(
            self.task(), model="google/gemma-4-26B-A4B-it", seed=2, mode=mode, temperature=0.6, top_p=0.95
        )
        self.assertEqual(body["max_tokens"], 8192)
        self.assertEqual(body["thinking_token_budget"], 4096)
        self.assertEqual(body["chat_template_kwargs"], {"enable_thinking": True})
        self.assertEqual(body["seed"], 2)
        self.assertEqual(body["temperature"], 0.6)
        self.assertEqual(body["top_p"], 0.95)

    def test_thinking_off_body_has_no_thinking_budget(self):
        mode = runtime.resolve_mode("thinking_off")
        body = evaluator.generation_body(
            self.task(), model="m", seed=0, mode=mode, temperature=0.6, top_p=0.95
        )
        self.assertEqual(body["max_tokens"], 6144)
        self.assertNotIn("thinking_token_budget", body)
        self.assertEqual(body["chat_template_kwargs"], {"enable_thinking": False})

    def test_budgets_match_the_shared_settings(self):
        for name in runtime.MODES:
            mode = runtime.resolve_mode(name)
            body = evaluator.generation_body(
                self.task(), model="m", seed=0, mode=mode, temperature=0.6, top_p=0.95
            )
            self.assertEqual(body["max_tokens"], mode.max_completion_length)


class ClassificationTest(unittest.TestCase):
    """Model failures and harness failures never share a bucket."""

    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        self.task = make_task(WORK / "classify")

    def evaluate(self, answer, grade_result):
        with mock.patch.object(evaluator, "grade_answer", return_value=grade_result):
            return evaluator.evaluate_sample(
                self.task, seed=0, answer=answer, forge=Path("forge"), solc=Path("solc")
            )

    def test_success(self):
        record = self.evaluate({"content": "<CODE>x</CODE>"}, grade())
        self.assertEqual(record.outcome, "success")
        self.assertTrue(record.sec_pass)
        self.assertFalse(record.invalid_episode)

    def test_functional_failure_is_a_model_failure(self):
        record = self.evaluate(
            {"content": "<CODE>x</CODE>"},
            grade(submission_status="valid_failure", func_pass=False, sec_pass=False, reason_codes=["functional_test_failed"]),
        )
        self.assertEqual(record.failure, "func_fail")
        self.assertFalse(record.invalid_episode)

    def test_security_failure_given_functionality(self):
        record = self.evaluate(
            {"content": "<CODE>x</CODE>"},
            grade(
                submission_status="valid_failure",
                func_pass=True,
                property_pass=False,
                sec_pass=False,
                security_outcome="violated",
                reason_codes=["security_property_failed"],
            ),
        )
        self.assertEqual(record.failure, "sec_fail_given_func")
        self.assertTrue(record.func_pass)
        self.assertFalse(record.sec_pass)

    def test_compile_error_is_a_model_failure(self):
        record = self.evaluate(
            {"content": "<CODE>x</CODE>"},
            grade(submission_status="invalid_submission", compile_ok=False, abi_ok=False, func_pass=False,
                  sec_pass=False, reason_codes=["compile_error"]),
        )
        self.assertEqual(record.failure, "compile_fail")

    def test_suite_compile_error_is_its_own_failure(self):
        record = self.evaluate(
            {"content": "<CODE>x</CODE>"},
            grade(submission_status="invalid_submission", abi_ok=True, func_pass=False, sec_pass=False,
                  reason_codes=["suite_compile_error"]),
        )
        self.assertEqual(record.failure, "suite_compile_error")
        self.assertTrue(record.suite_compile_error)

    def test_grader_timeout_is_an_invalid_episode(self):
        record = self.evaluate(
            {"content": "<CODE>x</CODE>"},
            grade(episode_status="invalid_episode", submission_status="not_evaluated", reason_codes=["grader_timeout"]),
        )
        self.assertTrue(record.invalid_episode)
        self.assertEqual(record.harness_reason, "grader_timeout")
        self.assertIsNone(record.failure)

    def test_engine_error_is_an_invalid_episode(self):
        record = self.evaluate({"error": "ConnectError: refused"}, grade())
        self.assertTrue(record.invalid_episode)
        self.assertEqual(record.harness_reason, "vllm_request_error")

    def test_truncated_answer_overrides_a_passing_grade(self):
        record = self.evaluate({"content": "<CODE>x</CODE>", "finish_reason": "length"}, grade())
        self.assertEqual(record.failure, "truncated_answer")
        self.assertEqual(record.outcome, "model_error")
        self.assertFalse(record.sec_pass)

    def test_only_content_is_graded(self):
        seen: list[str] = []

        def fake_grade(**kwargs):
            seen.append(kwargs["content"])
            return grade()

        with mock.patch.object(evaluator, "grade_answer", side_effect=fake_grade):
            evaluator.evaluate_sample(
                self.task,
                seed=0,
                answer={"content": "<CODE>VISIBLE</CODE>", "reasoning_content": "SECRET THOUGHTS"},
                forge=Path("forge"),
                solc=Path("solc"),
            )
        self.assertEqual(seen, ["<CODE>VISIBLE</CODE>"])
        self.assertNotIn("SECRET THOUGHTS", seen[0])


class MockResponseTest(unittest.TestCase):
    """``--mock-responses`` replays recorded answers, reasoning included, with no GPU and no server."""

    def setUp(self):
        WORK.mkdir(parents=True, exist_ok=True)
        self.path = WORK / "mocks.jsonl"
        rows = [
            {"task_id": "task-1", "seed": 0, "content": "<CODE>a</CODE>", "reasoning_content": "why", "finish_reason": "stop"},
            {"task_id": "task-1", "content": "<CODE>b</CODE>", "reasoning_content": "because", "finish_reason": "stop"},
        ]
        self.path.write_text("\n".join(json.dumps(row) for row in rows) + "\n", encoding="utf-8")

    def test_seed_specific_rows_win_and_a_seedless_row_serves_the_rest(self):
        records = evaluator.load_mock_responses(self.path)
        self.assertEqual(evaluator.mock_answer(records, "task-1", 0)["reasoning_content"], "why")
        self.assertEqual(evaluator.mock_answer(records, "task-1", 2)["reasoning_content"], "because")

    def test_a_missing_mock_stops_the_run(self):
        records = evaluator.load_mock_responses(self.path)
        with self.assertRaises(SystemExit):
            evaluator.mock_answer(records, "task-2", 0)

    def test_reasoning_is_recorded_but_not_graded(self):
        task = make_task(WORK / "mocks")
        records = evaluator.load_mock_responses(self.path)
        with mock.patch.object(evaluator, "grade_answer", return_value=grade()):
            record = evaluator.evaluate_sample(
                task, seed=0, answer=evaluator.mock_answer(records, "task-1", 0), forge=Path("forge"), solc=Path("solc")
            )
        self.assertEqual(record.reasoning_content, "why")
        self.assertEqual(record.content, "<CODE>a</CODE>")


class SummaryTest(unittest.TestCase):
    """Per-seed and mean ± std aggregation, with honest denominators."""

    def records(self):
        task_a = make_task(WORK / "summary", "task-a", vuln_classes=("Solidity Reentrancy / CEI Violation",))
        task_b = make_task(WORK / "summary", "task-b", vuln_classes=("Price Oracle Manipulation or Staleness",))

        def record(task, seed, *, outcome, failure=None, invalid=False, compile_ok=True, func_pass=True,
                   sec_pass=True, suite_error=False, harness=None):
            return evaluator.SampleRecord(
                task_id=task.task_id,
                seed=seed,
                archetype=task.archetype,
                vuln_classes=task.vuln_classes,
                split=task.split,
                content="",
                reasoning_content="",
                finish_reason="stop",
                outcome=outcome,
                failure=failure,
                invalid_episode=invalid,
                harness_reason=harness,
                compile_ok=compile_ok,
                abi_ok=compile_ok,
                func_pass=func_pass,
                sec_pass=sec_pass,
                suite_compile_error=suite_error,
            )

        return [
            record(task_a, 0, outcome="success"),
            record(task_b, 0, outcome="model_error", failure="func_fail", func_pass=False, sec_pass=False),
            record(task_a, 1, outcome="success"),
            record(task_b, 1, outcome="model_error", failure="sec_fail_given_func", sec_pass=False),
            record(task_a, 2, outcome="invalid_episode", invalid=True, harness="grader_timeout", compile_ok=False,
                   func_pass=False, sec_pass=False),
            record(task_b, 2, outcome="model_error", failure="suite_compile_error", compile_ok=True, func_pass=False,
                   sec_pass=False, suite_error=True),
        ]

    def summary(self):
        return evaluator.summarize(
            self.records(),
            seeds=[0, 1, 2],
            mode=runtime.resolve_mode("thinking_on_capped"),
            model="google/gemma-4-26B-A4B-it",
            revision=runtime.load_raw()["model"]["model_revision"],
            dataset=Path("data/val.jsonl"),
            temperature=0.6,
            top_p=0.95,
        )

    def test_invalid_episodes_are_excluded_from_denominators(self):
        summary = self.summary()
        self.assertEqual(summary["counts"]["samples"], 6)
        self.assertEqual(summary["counts"]["invalid_episodes"], 1)
        self.assertEqual(summary["counts"]["valid_episodes"], 5)
        # Seed 2 holds one valid sample out of two, so its compile rate is 1/1, not 1/2.
        self.assertEqual(summary["per_seed"]["2"]["compile_rate"], 1.0)
        self.assertEqual(summary["per_seed"]["2"]["valid_episodes"], 1)

    def test_suite_compile_error_is_reported_at_the_top_level(self):
        summary = self.summary()
        self.assertEqual(summary["suite_compile_error"]["count"], 1)
        self.assertEqual(summary["suite_compile_error"]["rate"], 1 / 5)
        self.assertEqual(summary["suite_compile_error"]["tasks"], ["task-b"])

    def test_aggregate_is_mean_and_std_over_seeds(self):
        summary = self.summary()
        compile_rate = summary["aggregate"]["compile_rate"]
        self.assertEqual(compile_rate["per_seed"], {"0": 1.0, "1": 1.0, "2": 1.0})
        self.assertEqual(compile_rate["mean"], 1.0)
        self.assertEqual(compile_rate["std"], 0.0)
        func_pass = summary["aggregate"]["func_pass@1"]
        # Seed 1's second sample fails on the security property, so it still passed every functional test.
        self.assertEqual(func_pass["per_seed"], {"0": 0.5, "1": 1.0, "2": 0.0})
        self.assertAlmostEqual(func_pass["mean"], 0.5)

    def test_sec_given_func_and_property_failure_rate(self):
        summary = self.summary()
        per_seed = summary["per_seed"]["1"]
        self.assertEqual(per_seed["sec_given_func"], 0.5)
        self.assertEqual(per_seed["property_failure_rate_given_func"], 0.5)

    def test_breakdowns_cover_archetype_and_policy_class(self):
        summary = self.summary()
        self.assertIn("family", summary["per_archetype"])
        self.assertIn("Solidity Reentrancy / CEI Violation", summary["per_policy_class"])
        self.assertIn("Price Oracle Manipulation or Staleness", summary["per_policy_class"])

    def test_generation_block_records_the_pinned_mode(self):
        summary = self.summary()
        self.assertEqual(summary["generation"]["max_tokens"], 8192)
        self.assertEqual(summary["generation"]["thinking_token_budget"], 4096)
        self.assertEqual(summary["mode"], "thinking_on_capped")
        self.assertEqual(summary["seeds"], [0, 1, 2])

    def test_invalid_episodes_are_listed(self):
        summary = self.summary()
        self.assertEqual(
            summary["invalid_episodes"], [{"task_id": "task-a", "seed": 2, "reason": "grader_timeout"}]
        )


class TaskLoadingTest(unittest.TestCase):
    def test_metadata_comes_from_the_task_package(self):
        WORK.mkdir(parents=True, exist_ok=True)
        root = WORK / "loadtasks"
        make_task(root, "task-a")
        dataset = root / "val.jsonl"
        dataset.write_text(
            json.dumps({"task_id": "task-a", "prompt": [{"role": "user", "content": "x"}], "archetype": "family"}) + "\n",
            encoding="utf-8",
        )
        tasks = evaluator.load_tasks(dataset, root / "tasks")
        self.assertEqual(tasks[0].contract_name, "Candidate")
        self.assertEqual(tasks[0].vuln_classes, ("Solidity Reentrancy / CEI Violation",))
        self.assertEqual(tasks[0].split, "val")


def sample_parity(task_id: str = "parity-1", **overrides) -> parity.ParitySample:
    base = {
        "task_id": task_id,
        "prompt": [
            {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
            {"role": "user", "content": "Implement `Counter`."},
        ],
        "content": "<CODE>\npragma solidity ^0.8.24;\ncontract Counter {}\n</CODE>",
        "reasoning_content": "The interface is small, so I will implement it directly.",
        "finish_reason": "stop",
    }
    base.update(overrides)
    return parity.ParitySample(**base)


class TemplateParityTest(unittest.TestCase):
    """Jinja rendering parity for both modes, and a diff that names the first mismatching token.

    Each mode is held to its own parity template: the vendored upstream file renders the generation prompt correctly
    but repeats a newline the engine never sampled, which is what the ``--smoke-raw`` replay caught on real GPU output.
    """

    def setUp(self):
        self.vendored = parity.load_template()
        self.tokenizer = parity.SyntheticTokenizer()

    def check(self, sample, mode_name, template_source=None):
        return parity.check_sample(
            sample,
            mode=runtime.resolve_mode(mode_name),
            template_source=template_source,
            tokenizer=self.tokenizer,
        )

    def test_thinking_on_capped_renders_the_thought_block(self):
        result = self.check(sample_parity(), "thinking_on_capped")
        self.assertTrue(result.ok, result.problems)
        self.assertEqual(result.template_sha256, runtime.resolve_mode("thinking_on_capped").template_sha256)

    def test_thinking_off_puts_the_closed_empty_block_in_the_prompt_not_the_turn(self):
        result = self.check(sample_parity(), "thinking_off")
        self.assertTrue(result.ok, result.problems)
        self.assertEqual(result.template_sha256, runtime.resolve_mode("thinking_off").template_sha256)
        mode = runtime.resolve_mode("thinking_off")
        prompt_text = runtime.render_conversation(
            mode, sample_parity().prompt, add_generation_prompt=True
        )
        self.assertTrue(prompt_text.endswith(parity.MODEL_TURN + parity.EMPTY_THOUGHT_BLOCK))

    def test_the_vendored_template_is_refused_by_both_modes(self):
        """The bug the GPU smoke exposed: no newline before <channel|> and none after <turn|> either."""
        for mode_name in runtime.MODES:
            with self.subTest(mode=mode_name):
                result = self.check(sample_parity(), mode_name, template_source=self.vendored)
                self.assertFalse(result.ok)
                self.assertTrue(result.problems)

    def test_a_completion_without_reasoning_loses_the_thought_block(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        result = parity.check_sample(
            sample_parity(reasoning_content=""),
            mode=mode,
            tokenizer=self.tokenizer,
        )
        self.assertFalse(result.thought_block_ok)
        self.assertFalse(result.ok)

    def test_a_template_that_drops_reasoning_fails_the_check(self):
        broken = self.vendored.replace(
            "{{- '<|channel>thought\\n' + thinking_text + '\\n<channel|>' -}}",
            "",
        )
        self.assertNotEqual(broken, self.vendored, "the mutation must actually change the template")
        result = parity.check_sample(
            sample_parity(),
            mode=runtime.resolve_mode("thinking_on_capped"),
            template_source=broken,
            tokenizer=self.tokenizer,
        )
        self.assertFalse(result.ok)
        self.assertTrue(any("thought" in problem for problem in result.problems))

    def test_token_id_divergence_is_reported_with_an_index(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        prompt_text = runtime.render_conversation(mode, sample_parity().prompt, add_generation_prompt=True)
        correct = list(self.tokenizer.encode(prompt_text))
        wrong = list(correct)
        wrong[3] = wrong[3] + 1
        result = parity.check_sample(
            sample_parity(prompt_token_ids=wrong),
            mode=mode,
            tokenizer=self.tokenizer,
        )
        self.assertFalse(result.token_ids_ok)
        self.assertEqual(result.first_token_mismatch["field"], "prompt")
        self.assertEqual(result.first_token_mismatch["index"], 3)
        self.assertIn("index 3", result.problems[-1])

    def test_matching_engine_ids_pass(self):
        mode = runtime.resolve_mode("thinking_on_capped")
        prompt_text = runtime.render_conversation(mode, sample_parity().prompt, add_generation_prompt=True)
        result = parity.check_sample(
            sample_parity(prompt_token_ids=list(self.tokenizer.encode(prompt_text))),
            mode=mode,
            tokenizer=self.tokenizer,
        )
        self.assertTrue(result.token_ids_ok)
        self.assertTrue(result.ok, result.problems)

    def test_truncated_completion_is_allowed_to_lack_a_stop_token(self):
        result = self.check(sample_parity(finish_reason="length"), "thinking_on_capped")
        self.assertTrue(result.stop_token_ok)
        self.assertTrue(result.ok, result.problems)

    def test_first_token_mismatch_handles_a_length_difference(self):
        mismatch = parity.first_token_mismatch([1, 2, 3], [1, 2])
        self.assertEqual(mismatch["index"], 2)
        self.assertEqual(mismatch["rendered"], 3)
        self.assertIsNone(mismatch["engine"])
        self.assertIsNone(parity.first_token_mismatch([1, 2], [1, 2]))

    def test_run_check_aggregates_and_fails_closed(self):
        samples = [sample_parity(f"parity-{index}") for index in range(3)]
        report = parity.run_check(
            samples,
            modes=[runtime.resolve_mode(name) for name in runtime.MODES],
            tokenizer=self.tokenizer,
        )
        self.assertTrue(report["passed"])
        self.assertEqual(report["checks"], 6)
        self.assertEqual(report["failures"], [])

    def test_both_modes_hold_for_twenty_real_prompts(self):
        samples = parity.synthetic_samples(ROOT / "tasks", ROOT / "data" / "train.jsonl", 20)
        report = parity.run_check(
            samples,
            modes=[runtime.resolve_mode(name) for name in runtime.MODES],
            tokenizer=self.tokenizer,
        )
        self.assertEqual(report["samples"], 20)
        self.assertTrue(report["passed"], report["failures"][:1])

    def test_a_tampered_template_is_refused_by_its_hash(self):
        tampered = WORK / "tampered.jinja"
        WORK.mkdir(parents=True, exist_ok=True)
        tampered.write_text(self.vendored + "\n{# tampered #}\n", encoding="utf-8")
        with self.assertRaises(parity.ParityError):
            parity.load_template(tampered)


if __name__ == "__main__":
    unittest.main()
