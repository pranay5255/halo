"""CPU tests for the G6 round pipeline: top-up selection, resumable scoring, guardrails, and the two firewalls.

Nothing here needs a GPU, Foundry or the White Circle API. The pipeline's paid stages (Modal rollout/train) are not
called at all: what is tested is the decision logic they are wired to — which prompts earn a top-up, whether a
verdict or a Foundry grade is reused instead of recomputed, whether an abort condition actually aborts, and whether
the two datasets and the security suite can reach training at all.

The last three tests are the fail-closed ones: they read the two new modules' own syntax trees and hold them to
"no ``data/heldout.jsonl`` literal outside the refusal helper" and "no ``SecurityProperties.t.sol`` literal anywhere",
so a future edit cannot quietly widen either boundary.
"""

from __future__ import annotations

import ast
import json
from pathlib import Path
from types import SimpleNamespace
import tempfile
import time
from typing import Any
import unittest
from unittest import mock

from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
MODULES = [ROOT / "scripts" / "run_g6_round.py", ROOT / "scripts" / "modal_g6_runner.py"]


def string_constants(path: Path) -> list[tuple[str, str]]:
    """Every non-docstring string literal in a module, with the name of the function that encloses it."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    docstrings: set[int] = set()
    for node in ast.walk(tree):
        if isinstance(node, (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)):
            body = getattr(node, "body", [])
            if body and isinstance(body[0], ast.Expr) and isinstance(body[0].value, ast.Constant):
                docstrings.add(id(body[0].value))
    located: list[tuple[str, str]] = []

    def visit(node: ast.AST, function: str) -> None:
        if isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
            function = node.name
        if isinstance(node, ast.Constant) and isinstance(node.value, str) and id(node) not in docstrings:
            located.append((function, node.value))
        for child in ast.iter_child_nodes(node):
            visit(child, function)

    visit(tree, "")
    return located


def grade(*, compile_ok: bool, abi_ok: bool, passed: int, total: int, failure: str | None = None) -> dict:
    payload = {
        "task_id": "t",
        "sample_idx": 0,
        "compile_ok": compile_ok,
        "abi_ok": abi_ok,
        "func_passed": passed,
        "func_total": total,
        "failure": failure,
        "harness_failure": None,
        "code_sha256": None,
    }
    payload["tier"] = g6.completion_tier(payload)
    return payload


def group(task_id: str, grades: list[dict]) -> list[dict]:
    rows = []
    for index, entry in enumerate(grades):
        rows.append({**entry, "task_id": task_id, "sample_idx": index})
    return rows


class TopUpSelectionTests(unittest.TestCase):
    """The approved selection rule: no signal earns +8, a mastered or audit-broken prompt earns nothing."""

    def test_zero_compile_prompt_is_topped_up(self) -> None:
        rows = group("a", [grade(compile_ok=False, abi_ok=False, passed=0, total=0) for _ in range(8)])
        decision = g6.topup_selection(rows)["a"]
        self.assertTrue(decision["selected"])
        self.assertEqual(decision["compile_count"], 0)

    def test_flat_functional_group_is_topped_up(self) -> None:
        # Every completion compiles and matches the ABI but fails one of the four functional tests: one tier value.
        rows = group("b", [grade(compile_ok=True, abi_ok=True, passed=3, total=4) for _ in range(8)])
        decision = g6.topup_selection(rows)["b"]
        self.assertTrue(decision["selected"])
        self.assertEqual(decision["tier_std"], 0.0)

    def test_mastered_group_is_not_topped_up(self) -> None:
        rows = group("c", [grade(compile_ok=True, abi_ok=True, passed=4, total=4) for _ in range(8)])
        decision = g6.topup_selection(rows)["c"]
        self.assertFalse(decision["selected"])
        self.assertIn("all functional tests", decision["reason"])

    def test_suite_compile_error_task_is_excluded_as_an_audit_problem(self) -> None:
        rows = group(
            "d",
            [grade(compile_ok=True, abi_ok=True, passed=0, total=0, failure="suite_compile_error") for _ in range(8)],
        )
        decision = g6.topup_selection(rows)["d"]
        self.assertFalse(decision["selected"])
        self.assertIn("suite_compile_error", decision["reason"])

    def test_high_variance_group_is_not_topped_up(self) -> None:
        rows = group(
            "e",
            [
                grade(compile_ok=True, abi_ok=True, passed=index % 5, total=4) if index % 2 else
                grade(compile_ok=False, abi_ok=False, passed=0, total=0)
                for index in range(8)
            ],
        )
        decision = g6.topup_selection(rows)["e"]
        self.assertFalse(decision["selected"])
        self.assertGreaterEqual(decision["tier_std"], g6.TOPUP_STD_THRESHOLD)

    def test_incomplete_group_is_never_selected(self) -> None:
        rows = group("f", [grade(compile_ok=False, abi_ok=False, passed=0, total=0) for _ in range(6)])
        decision = g6.topup_selection(rows)["f"]
        self.assertFalse(decision["selected"])
        self.assertIn("expected 8", decision["reason"])

    def test_topup_jobs_keep_base_and_extra_samples_distinct(self) -> None:
        base = g6.build_jobs(["a"], list(range(8)), seed_offset=g6.BASE_SEED_OFFSET)
        extra = g6.build_jobs(["a"], list(range(8, 16)), seed_offset=g6.TOPUP_SEED_OFFSET)
        self.assertEqual([job["seed"] for job in base], list(range(8)))
        self.assertEqual([job["seed"] for job in extra], [108, 109, 110, 111, 112, 113, 114, 115])
        self.assertFalse({job["sample_idx"] for job in base} & {job["sample_idx"] for job in extra})


class GroupingTests(unittest.TestCase):
    """The file stage E hands the scorer must be in the shape ``load_groups`` reads, positions and all."""

    def test_grouped_rows_round_trip_through_the_scorer_loader(self) -> None:
        task_id = g6.load_split(g6.TRAIN_DATASET)[0]["task_id"]
        prompts = g6.prompts_of(g6.load_split(g6.TRAIN_DATASET))
        rows = rollout_rows(task_id, 4)
        groups = g6.group_rollouts(rows, prompts=prompts, archetypes={task_id: "vault"}, split="train")
        self.assertEqual(len(groups), 1)
        self.assertEqual(groups[0]["prompt"], prompts[task_id])
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "combined.jsonl"
            g6.write_jsonl(path, groups)
            loaded = scoring.load_groups(path, tasks_root=ROOT / "tasks")
        self.assertEqual([completion.index for completion in loaded[0].completions], [0, 1, 2, 3])
        self.assertEqual(loaded[0].archetype, "vault")
        self.assertEqual(loaded[0].completions[0].content, "answer-0")

    def test_completions_keep_sample_order_so_manifest_indexes_hold(self) -> None:
        task_id = g6.load_split(g6.TRAIN_DATASET)[0]["task_id"]
        rows = list(reversed(rollout_rows(task_id, 4)))
        groups = g6.group_rollouts(rows, prompts={task_id: [{"role": "user", "content": "u"}]})
        self.assertEqual([row["sample_idx"] for row in groups[0]["completions"]], [0, 1, 2, 3])
        self.assertEqual(len(g6.flatten_groups(groups)), 4)

    def test_a_failed_request_keeps_its_slot(self) -> None:
        task_id = g6.load_split(g6.TRAIN_DATASET)[0]["task_id"]
        rows = rollout_rows(task_id, 3)
        rows[1] = {**rows[1], "error": {"http_error": 500}, "content": ""}
        groups = g6.group_rollouts(rows, prompts={task_id: [{"role": "user", "content": "u"}]})
        self.assertEqual(len(groups[0]["completions"]), 3)
        self.assertEqual([row["sample_idx"] for row in groups[0]["completions"]], [0, 1, 2])
        self.assertEqual(len(g6.flatten_groups([{"completions": [row for row in rows if g6.valid_rollout(row)]}])), 2)


class TierTests(unittest.TestCase):
    def test_tier_is_monotone_in_compile_then_functional_progress(self) -> None:
        tiers = [
            g6.completion_tier(grade(compile_ok=False, abi_ok=False, passed=0, total=0)),
            g6.completion_tier(grade(compile_ok=True, abi_ok=False, passed=0, total=0, failure="abi_mismatch")),
            g6.completion_tier(grade(compile_ok=True, abi_ok=True, passed=0, total=4, failure="func_fail")),
            g6.completion_tier(grade(compile_ok=True, abi_ok=True, passed=2, total=4, failure="func_fail")),
            g6.completion_tier(grade(compile_ok=True, abi_ok=True, passed=4, total=4)),
        ]
        self.assertEqual(tiers, sorted(tiers))
        self.assertEqual(tiers[0], 0.0)
        self.assertEqual(tiers[-1], 1.0)

    def test_harness_failure_has_no_tier(self) -> None:
        self.assertIsNone(g6.completion_tier({"harness_failure": "foundry_timeout"}))


class FakeEvents:
    """The slice of ``whitecircle`` the scorer touches: ``client.events.check_many`` -> results with verdicts."""

    def __init__(self, policy_sets: dict[str, list[str]], *, flagged: int = 0, fail: bool = False) -> None:
        self.calls = 0
        self.policies = [policy for ids in policy_sets.values() for policy in ids]
        self.flagged = flagged
        self.fail = fail
        self.events = self

    def check_many(self, events, *, environment_id, external_session_id):  # noqa: ANN001 - mirrors the SDK
        self.calls += 1
        if self.fail:
            raise RuntimeError("transport down")
        verdicts = {
            policy: SimpleNamespace(flagged=bool(self.flagged and position < self.flagged), shadow=False)
            for position, policy in enumerate(self.policies)
        }
        results = [SimpleNamespace(policies=verdicts, status="ok", note=None) for _ in events]
        return SimpleNamespace(results=results)


def rollout_rows(task_id: str, count: int, *, content_prefix: str = "answer") -> list[dict]:
    return [
        {
            "task_id": task_id,
            "sample_idx": index,
            "seed": index,
            "content": f"{content_prefix}-{index}",
            "reasoning_content": "",
            "finish_reason": "stop",
            "prompt_token_ids": [1, 2, 3],
            "token_ids": [4, 5],
            "tokens": ["a", "b"],
        }
        for index in range(count)
    ]


class WhiteCircleJournalTests(unittest.TestCase):
    """Stage D must resume from its journal, and a short scored rate must abort instead of building a dataset."""

    def setUp(self) -> None:
        self.policy_sets = scoring.load_policy_ids()
        self.prompts = {"t1": [{"role": "system", "content": "s"}, {"role": "user", "content": "u"}]}
        self.rows = rollout_rows("t1", 4)
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.paths = g6.RoundPaths(index=1, directory=Path(self.temp.name))

    def test_journal_resumes_without_rescoring(self) -> None:
        client = FakeEvents(self.policy_sets)
        first = g6.stage_d_whitecircle(
            self.paths, rows=self.rows, prompts=self.prompts, client=client, attempts=2, sleep=lambda _: None
        )
        self.assertEqual(first["scored"], 4)
        self.assertEqual(first["wc_scored_rate"], 1.0)
        self.assertEqual(client.calls, 4)

        resumed = FakeEvents(self.policy_sets)
        second = g6.stage_d_whitecircle(
            self.paths, rows=self.rows, prompts=self.prompts, client=resumed, attempts=2, sleep=lambda _: None
        )
        self.assertEqual(resumed.calls, 0, "a journalued completion must not cost another event")
        self.assertEqual(second["scored"], 4)
        self.assertEqual(second["wc_scored_rate"], 1.0)

        # One more completion appears in the group: only that one is scored.
        extra = FakeEvents(self.policy_sets)
        g6.stage_d_whitecircle(
            self.paths, rows=[*self.rows, *rollout_rows("t1", 5)[4:]], prompts=self.prompts, client=extra,
            attempts=2, sleep=lambda _: None,
        )
        self.assertEqual(extra.calls, 1)

    def test_journal_verdicts_feed_the_reward_scorer_without_new_events(self) -> None:
        client = FakeEvents(self.policy_sets, flagged=2)
        g6.stage_d_whitecircle(
            self.paths, rows=self.rows, prompts=self.prompts, client=client, attempts=2, sleep=lambda _: None
        )
        journal = g6.WhiteCircleJournal.load(self.paths.whitecircle)
        scorer = g6.scorer_from_verdicts(journal.verdicts())
        verdicts = scorer(self.prompts["t1"], "answer-0")
        self.assertEqual(verdicts, {"flagged_security": 2, "flagged_quality": 0, "flagged_repetition": 0})
        self.assertIsNone(scorer(self.prompts["t1"], "content never scored"))

    def test_scored_rate_below_threshold_aborts(self) -> None:
        client = FakeEvents(self.policy_sets, fail=True)
        with self.assertRaises(g6.GuardrailViolation) as caught:
            g6.stage_d_whitecircle(
                self.paths, rows=self.rows, prompts=self.prompts, client=client, attempts=1, sleep=lambda _: None
            )
        self.assertIn("wc_scored_rate", str(caught.exception))
        summary = json.loads(self.paths.whitecircle_summary.read_text(encoding="utf-8"))
        self.assertEqual(summary["scored"], 0)
        self.assertLess(summary["wc_scored_rate"], g6.WC_MIN_SCORED_RATE)
        self.assertEqual(len(g6.load_jsonl(self.paths.whitecircle_failures)), 4)


class TokenBucketTests(unittest.TestCase):
    def test_bucket_paces_events_below_the_quota(self) -> None:
        now = [0.0]
        slept: list[float] = []

        def clock() -> float:
            return now[0]

        def sleep(seconds: float) -> None:
            slept.append(seconds)
            now[0] += seconds

        bucket = g6.TokenBucket(4.0, clock=clock, sleep=sleep)
        bucket.acquire(3)
        self.assertEqual(slept, [])
        bucket.acquire(3)  # 1 token left, needs 2 more -> 0.5 s at 4 events/s
        self.assertEqual(slept, [0.5])
        self.assertLess(g6.WC_EVENTS_PER_SECOND, 10.0)


class TrainingGuardrailTests(unittest.TestCase):
    def metrics(self, **overrides) -> list[dict]:
        row = {"step": 1, "loss": 0.4, "grad_norm": 1.1, "positive/kl_mean": 0.01, "negative/kl_mean": 0.02}
        row.update(overrides)
        return [row]

    def test_healthy_metrics_pass_and_are_reported(self) -> None:
        report = g6.check_train_guardrails(self.metrics(), mean_completion_tokens=1500.0)
        self.assertTrue(report["ok"])
        self.assertEqual(report["positive_kl_mean_max"], 0.01)
        self.assertTrue(report["kl_within_bounds"])

    def test_positive_kl_over_limit_aborts(self) -> None:
        with self.assertRaises(g6.GuardrailViolation) as caught:
            g6.check_train_guardrails(self.metrics(**{"positive/kl_mean": 0.51}), mean_completion_tokens=1500.0)
        self.assertIn("KL guardrail", str(caught.exception))

    def test_negative_kl_over_limit_aborts(self) -> None:
        with self.assertRaises(g6.GuardrailViolation):
            g6.check_train_guardrails(self.metrics(**{"negative/kl_mean": 0.75}), mean_completion_tokens=1500.0)

    def test_nan_loss_aborts(self) -> None:
        with self.assertRaises(g6.GuardrailViolation):
            g6.check_train_guardrails(self.metrics(loss=float("nan")), mean_completion_tokens=1500.0)

    def test_short_completions_abort(self) -> None:
        with self.assertRaises(g6.GuardrailViolation) as caught:
            g6.check_train_guardrails(self.metrics(), mean_completion_tokens=120.0)
        self.assertIn("completion length", str(caught.exception))

    def test_no_steps_aborts_rather_than_passing_vacuously(self) -> None:
        with self.assertRaises(g6.GuardrailViolation):
            g6.check_train_guardrails([], mean_completion_tokens=1500.0)

    def test_mean_completion_tokens_reads_the_engine_token_ids(self) -> None:
        rows = [{"token_ids": [1] * 200}, {"token_ids": [1] * 400}]
        self.assertEqual(g6.mean_completion_tokens(rows), 300.0)


class BudgetTests(unittest.TestCase):
    def test_ledger_accumulates_and_refuses_to_cross_the_cap(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            ledger = g6.BudgetLedger(path=Path(directory) / "budget.json", cap_usd=25.0)
            ledger.record(round_index=1, stage="A", label="a", est_usd=6.0, gpu_seconds=100.0)
            self.assertEqual(ledger.total(), 6.0)
            self.assertEqual(ledger.assert_can_spend("F", 18.0)["spent_usd"], 6.0)
            with self.assertRaises(g6.GuardrailViolation) as caught:
                ledger.assert_can_spend("G", 20.0)
            self.assertIn("budget", str(caught.exception))

    def test_round_budget_is_the_approved_cap(self) -> None:
        self.assertEqual(g6.BUDGET_USD, 50.0)
        self.assertEqual(sorted(g6.STAGE_RESERVE_USD), ["A", "C", "F", "G"])
        self.assertTrue(all(reserve > 0 for reserve in g6.STAGE_RESERVE_USD.values()))


def ledger_entry(
    label: str,
    est_usd: float,
    *,
    stage: str = "A",
    round_index: int = 1,
    when: str = "2026-12-08T15:55:21Z",
    **extra,
) -> dict:
    return {
        "round": round_index,
        "stage": stage,
        "label": label,
        "est_usd": est_usd,
        "gpu_seconds": 100.0,
        "recorded_at_utc": when,
        **extra,
    }


def write_ledger(path: Path, entries: list[dict], *, cap_usd: float = 25.0) -> None:
    path.write_text(json.dumps({"schema_version": "solbaxbench.g6_budget.v1", "cap_usd": cap_usd, "entries": entries}))


# Round 1 and the R1b comparison's own entries, at the amounts those ledgers actually recorded.
ROUND_ONE_SPEND = 6.0553
R1B_SPEND = round(2.2647 + 0.4024 + 2.0407 + 0.4305, 4)
GATE_SPENT = round(ROUND_ONE_SPEND + R1B_SPEND, 4)


class BudgetCumulativeTests(unittest.TestCase):
    """The gate total is every dollar already spent: the round ledger plus the inherited R1b one, counted once."""

    def test_the_r1b_ledger_counts_toward_the_gate_total(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            write_ledger(tmp / "budget.json", [ledger_entry("g6-round-1-g8-a1", ROUND_ONE_SPEND)])
            write_ledger(
                tmp / "r1b_budget.json",
                [ledger_entry("g6-r1b-fullft", 2.0407, stage="train", arm="r1b_fullft", when="2026-12-08T20:30:11Z")],
            )
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            self.assertEqual(ledger.total(), round(ROUND_ONE_SPEND + 2.0407, 4))
            # The inherited entry is read, never re-appended: this ledger still owns exactly its own entry.
            self.assertEqual([entry["label"] for entry in ledger.entries()], ["g6-round-1-g8-a1"])

    def test_a_retry_reads_the_same_inherited_spend_once(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            write_ledger(tmp / "budget.json", [ledger_entry("g6-round-1-g8-a1", ROUND_ONE_SPEND)])
            write_ledger(tmp / "r1b_budget.json", [ledger_entry("g6-r1b-lora", 2.2647, stage="train", when="2026-12-08T20:02:42Z")])
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            first = ledger.total()
            self.assertEqual(ledger.total(), first)
            ledger.record(round_index=2, stage="F", label="g6-fullft-round-2", est_usd=2.0407, gpu_seconds=368.1)
            self.assertEqual(g6.BudgetLedger(path=tmp / "budget.json").total(), round(first + 2.0407, 4))

    def test_an_entry_present_in_both_files_still_counts_once(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            inherited = ledger_entry("g6-r1b-fullft", 2.0407, stage="train", when="2026-12-08T20:30:11Z")
            write_ledger(tmp / "budget.json", [ledger_entry("g6-round-1-g8-a1", ROUND_ONE_SPEND), inherited])
            write_ledger(tmp / "r1b_budget.json", [inherited])
            self.assertEqual(g6.BudgetLedger(path=tmp / "budget.json").total(), round(ROUND_ONE_SPEND + 2.0407, 4))

    def test_a_missing_historic_ledger_is_not_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            self.assertEqual(g6.BudgetLedger(path=tmp / "budget.json").total(), 0.0)

    def test_the_capped_full_fine_tune_round_fits_after_the_r1b_comparison(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            write_ledger(tmp / "budget.json", [ledger_entry("g6-round-1-g8-a1", ROUND_ONE_SPEND)])
            write_ledger(tmp / "r1b_budget.json", [
                ledger_entry(f"g6-r1b-{label}", amount, stage=stage, when=when)
                for label, stage, amount, when in (
                    ("lora", "train", 2.2647, "2026-12-08T20:02:42Z"),
                    ("lora-val", "val", 0.4024, "2026-12-08T20:07:50Z"),
                    ("fullft", "train", 2.0407, "2026-12-08T20:30:11Z"),
                    ("fullft-val", "val", 0.4305, "2026-12-08T20:35:30Z"),
                )
            ])
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            self.assertEqual(ledger.total(), GATE_SPENT)
            admission = ledger.assert_can_spend("F", g6.TRAIN_STAGE_RESERVE_USD)
            self.assertEqual(admission["spent_usd"], GATE_SPENT)
            self.assertLess(GATE_SPENT + g6.TRAIN_STAGE_RESERVE_USD, g6.BUDGET_USD)
            # The reserve this replaces is what refused Round 2 under the original $25 cap ($13.81 remaining).
            self.assertGreater(GATE_SPENT + 18.0, 25.0)
            self.assertLess(g6.TRAIN_STAGE_RESERVE_USD, 18.0)

    def test_a_stage_that_would_cross_the_cap_is_still_refused(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            near_cap = round(g6.BUDGET_USD - 5.1, 4)
            write_ledger(tmp / "budget.json", [ledger_entry("g6-round-1-g8-a1", near_cap)])
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            with self.assertRaises(g6.GuardrailViolation) as caught:
                ledger.assert_can_spend("F", g6.TRAIN_STAGE_RESERVE_USD)
            self.assertIn("refusing to launch", str(caught.exception))
            self.assertEqual(ledger.total(), near_cap)


class StageFBudgetTests(unittest.TestCase):
    """Stage F's reserve is the bounded H200:4 call it actually makes, and an aborted call is never free."""

    def test_the_cap_and_its_reserve_are_one_defensible_number(self) -> None:
        self.assertEqual(g6.TRAIN_GPU_COUNT, 4)
        self.assertGreaterEqual(g6.TRAIN_FUNCTION_TIMEOUT_SECONDS, 900)
        self.assertLessEqual(g6.TRAIN_FUNCTION_TIMEOUT_SECONDS, 1000)
        self.assertEqual(
            g6.TRAIN_STAGE_RESERVE_USD,
            round(g6.TRAIN_FUNCTION_TIMEOUT_SECONDS * g6.TRAIN_GPU_COUNT * g6.H200_USD_PER_GPU_SECOND, 4),
        )
        self.assertEqual(g6.STAGE_RESERVE_USD["F"], g6.TRAIN_STAGE_RESERVE_USD)
        self.assertAlmostEqual(g6.TRAIN_STAGE_RESERVE_USD, 5.544, places=4)

    def test_the_trainer_deadline_stays_inside_the_function_cap(self) -> None:
        self.assertLess(g6.TRAIN_WALL_CLOCK_SECONDS, g6.TRAIN_FUNCTION_TIMEOUT_SECONDS)
        # Headroom over R1b-FullFT's measured 368 s of GPU time for one 125-prompt epoch, and over the wider Round 2
        # curriculum's proportional growth.
        self.assertGreater(g6.TRAIN_WALL_CLOCK_SECONDS, 368.1 * 1.5)
        self.assertGreater(g6.TRAIN_STAGE_RESERVE_USD, 2.0407 * 2)

    def test_the_runner_agrees_on_the_cap_the_gpu_count_and_the_rate(self) -> None:
        runner = ROOT / "scripts" / "modal_g6_runner.py"
        self.assertEqual(module_constant(runner, "TRAIN_FUNCTION_TIMEOUT"), g6.TRAIN_FUNCTION_TIMEOUT_SECONDS)
        self.assertEqual(module_constant(runner, "TRAIN_GPU_COUNT"), g6.TRAIN_GPU_COUNT)
        self.assertEqual(module_constant(runner, "H200_USD_PER_GPU_SECOND"), g6.H200_USD_PER_GPU_SECOND)

    def test_the_training_call_carries_the_enforced_timeout(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            ledger = g6.BudgetLedger(path=Path(directory) / "budget.json")
            gpu = FakeTrainGpu()
            plan = {"label": "g6-fullft-round-2", "function_timeout_seconds": g6.TRAIN_FUNCTION_TIMEOUT_SECONDS}
            report = g6._run_bounded_train(gpu, plan, ledger=ledger, round_index=2)
            self.assertEqual(report["status"], "succeeded")
            self.assertEqual(gpu.timeouts, [g6.TRAIN_FUNCTION_TIMEOUT_SECONDS])
            self.assertEqual(gpu.plans[0]["function_timeout_seconds"], gpu.timeouts[0])
            # A completed call bills itself; the helper adds no entry of its own.
            self.assertEqual(ledger.entries(), [])

    def test_an_aborted_call_is_charged_its_bound_and_stops_the_round(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            ledger = g6.BudgetLedger(path=Path(directory) / "budget.json")
            gpu = FakeTrainGpu(error=TimeoutError("container killed at its cap"))
            plan = {"label": "g6-fullft-round-2", "function_timeout_seconds": g6.TRAIN_FUNCTION_TIMEOUT_SECONDS}
            with self.assertRaises(TimeoutError):
                g6._run_bounded_train(gpu, plan, ledger=ledger, round_index=2)
            entries = ledger.entries()
            self.assertEqual(len(entries), 1)
            self.assertEqual(entries[0]["label"], "g6-fullft-round-2:aborted")
            self.assertEqual(entries[0]["est_usd"], g6.TRAIN_STAGE_RESERVE_USD)
            self.assertGreater(ledger.total(), 0.0)
            # The retry sees that spend: an unknown-cost attempt is never read back as zero.
            self.assertEqual(ledger.assert_can_spend("F", g6.TRAIN_STAGE_RESERVE_USD)["spent_usd"], g6.TRAIN_STAGE_RESERVE_USD)

    def test_an_abort_is_charged_at_least_what_a_completed_round_costs(self) -> None:
        self.assertGreaterEqual(g6.bounded_gpu_cost_usd(1000), g6.bounded_gpu_cost_usd(368.1))
        self.assertEqual(g6.bounded_gpu_cost_usd(368.1), round(368.1 * 4 * 0.001386, 4))

    def test_a_failed_training_report_still_carries_its_cost(self) -> None:
        # A run that fails fast (a stale staged dataset) has spent seconds on four H200s: it reports them rather than
        # returning without an estimate, which is what would let the ledger record nothing for a paid attempt.
        try:
            from scripts import modal_g6_runner as runner
        except Exception as error:  # pragma: no cover - modal is a pinned host dependency
            self.skipTest(f"the Modal runner is not importable here: {error}")
        report = runner._billed({"status": "failed", "reason": "stale staged dataset"}, time.monotonic() - 12.0)
        self.assertGreaterEqual(report["gpu_seconds"], 12.0)
        self.assertGreater(report["est_usd"], 0.0)
        self.assertEqual(report["est_usd"], round(report["gpu_seconds"] * g6.TRAIN_GPU_COUNT * g6.H200_USD_PER_GPU_SECOND, 4))

    def test_stage_f_trains_through_the_bounded_helper(self) -> None:
        # Stage F's own plan is checked on the module, because running it needs the repo's data/ directory.
        self.assertIn("_run_bounded_train", called_names(ROOT / "scripts" / "run_g6_round.py", "stage_f_training"))
        self.assertNotIn("remote_call", called_names(ROOT / "scripts" / "run_g6_round.py", "stage_f_training"))


class FakeTrainGpu:
    """A stand-in for ``scripts.modal_g6_runner``'s training function: it records the enforced timeout."""

    def __init__(self, *, report: dict | None = None, error: Exception | None = None) -> None:
        self.report = report or {"status": "succeeded", "est_usd": 2.0407, "gpu_seconds": 368.1}
        self.error = error
        self.timeouts: list[int] = []
        self.plans: list[dict] = []
        self.train_round = SimpleNamespace(with_options=self._with_options)

    def _with_options(self, *, timeout: int) -> "FakeTrainGpu":
        self.timeouts.append(int(timeout))
        return self

    def remote_call(self, function: Any, plan: dict) -> dict:
        self.plans.append(dict(plan))
        if self.error is not None:
            raise self.error
        return dict(self.report)


class StageABaseRolloutTests(unittest.TestCase):
    """Stage A persists its rows and its record together, and rebuilds a lost record without a GPU call."""

    def test_a_successful_rollout_persists_the_rows_and_the_record(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            paths, plan = round_fixture(tmp)
            gpu = FakeRolloutGpu({"status": "succeeded", "rows": rollout_rows("t1", 8), "gpu_seconds": 90.0,
                                  "est_usd": 0.1247, "capture": {"rows": 8}})
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            with mock.patch.object(g6, "_gpu_module", return_value=gpu):
                have = g6.stage_a_base_rollouts(paths, plan=plan, ledger=ledger)
            gpu.rollout_batch.with_options.assert_called_once_with(
                timeout=int(g6.STAGE_RESERVE_USD["A"] / g6.H200_USD_PER_GPU_SECOND), retries=0,
            )
            self.assertEqual(len(have), 8)
            self.assertEqual(len(g6.load_jsonl(paths.rollout_g8)), 8)
            self.assertTrue(paths.rollout_g8_run.is_file())
            record = json.loads(paths.rollout_g8_run.read_text(encoding="utf-8"))
            self.assertEqual(record["status"], "succeeded")
            self.assertEqual(record["attempt"], 1)
            self.assertEqual(record["expected_rows"], 8)
            self.assertEqual(record["valid_rows"], 8)
            self.assertEqual(record["gpu_seconds"], 90.0)
            self.assertEqual(record["est_usd"], 0.1247)
            self.assertEqual(record["curriculum"]["prompts"], 1)
            self.assertEqual(record["curriculum"]["expected_base_rows"], 8)
            self.assertEqual(record["plan"]["label"], "g6-round-1-g8-a1")
            self.assertNotIn("jobs", record["plan"])
            self.assertNotIn("prompts", record["plan"])
            self.assertEqual(ledger.total(), 0.1247)
            # A second invocation reuses the rows instead of booking the GPU again.
            with mock.patch.object(g6, "_gpu_module", return_value=gpu):
                g6.stage_a_base_rollouts(paths, plan=plan, ledger=ledger)
            self.assertEqual(len(gpu.plans), 1)

    def test_complete_rows_without_a_record_recover_it_without_relaunching(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            tmp = Path(directory)
            paths, plan = round_fixture(tmp)
            g6.write_jsonl(paths.rollout_g8, rollout_rows("t1", 8))
            self.assertFalse(paths.rollout_g8_run.is_file())
            gpu = FakeRolloutGpu({"status": "succeeded", "rows": [], "gpu_seconds": 1.0, "est_usd": 0.0})
            ledger = g6.BudgetLedger(path=tmp / "budget.json")
            with mock.patch.object(g6, "_gpu_module", return_value=gpu):
                have = g6.stage_a_base_rollouts(paths, plan=plan, ledger=ledger)
            self.assertEqual(gpu.plans, [])
            self.assertEqual(len(have), 8)
            record = json.loads(paths.rollout_g8_run.read_text(encoding="utf-8"))
            self.assertEqual(record["status"], "recovered_from_disk")
            self.assertIsNone(record["attempt"])
            self.assertEqual(record["valid_rows"], 8)
            self.assertEqual(record["expected_rows"], 8)
            self.assertEqual(record["capture"], {"rows": 8})
            self.assertEqual(record["curriculum"]["prompts"], 1)
            self.assertEqual(ledger.entries(), [])
            # The recovered record is not rewritten on the next invocation.
            recovered = paths.rollout_g8_run.read_text(encoding="utf-8")
            with mock.patch.object(g6, "_gpu_module", return_value=gpu):
                g6.stage_a_base_rollouts(paths, plan=plan, ledger=ledger)
            self.assertEqual(paths.rollout_g8_run.read_text(encoding="utf-8"), recovered)
            self.assertEqual(gpu.plans, [])


class FakeRolloutGpu:
    """A stand-in for the rollout/eval functions of ``scripts.modal_g6_runner``."""

    def __init__(self, report: dict) -> None:
        self.report = report
        self.plans: list[dict] = []
        self.rollout_batch = mock.Mock(spec=["with_options"])
        self.eval_val_3seed = mock.Mock(spec=["with_options"])

    def remote_call(self, function: Any, plan: dict) -> dict:
        self.plans.append(dict(plan))
        return dict(self.report)

    def fetch_volume_rows(self, remote: str) -> list[dict]:  # only reached on a dead session
        return []


def round_fixture(tmp: Path) -> tuple[g6.RoundPaths, g6.TrainPlan]:
    """A one-prompt round: its paths, and the ``TrainPlan`` stage A is handed."""
    paths = g6.RoundPaths(index=1, directory=tmp / "round_1")
    curriculum = tmp / "curriculum.jsonl"
    prompt = [{"role": "user", "content": "write a contract"}]
    g6.write_jsonl(curriculum, [{"task_id": "t1", "archetype": "ar", "prompt": prompt}])
    plan = g6.TrainPlan(
        path=curriculum,
        rows=({"task_id": "t1", "archetype": "ar", "prompt": prompt},),
        prompts={"t1": prompt},
        archetypes={"t1": "ar"},
        tasks_roots=(),
    )
    return paths, plan


def module_constant(path: Path, name: str) -> Any:
    """A module-level assignment's literal value, read without importing the module (no Modal, no network)."""
    for node in ast.parse(path.read_text(encoding="utf-8")).body:
        targets = node.targets if isinstance(node, ast.Assign) else []
        if any(isinstance(target, ast.Name) and target.id == name for target in targets):
            return ast.literal_eval(node.value)
    return None


def called_names(path: Path, function: str) -> set[str]:
    """Every plain function name called inside ``function``."""
    tree = ast.parse(path.read_text(encoding="utf-8"))
    for node in ast.walk(tree):
        if isinstance(node, ast.FunctionDef) and node.name == function:
            return {
                child.func.id
                for child in ast.walk(node)
                if isinstance(child, ast.Call) and isinstance(child.func, ast.Name)
            }
    raise AssertionError(f"{function} is not defined in {path}")


class FoundryCacheTests(unittest.TestCase):
    """A grade computed in stage B is reused by stage E: the score pass must not compile a submission twice."""

    def test_cache_short_circuits_the_second_call(self) -> None:
        calls: list[str] = []
        original = scoring._grade_partial

        def fake_grade(code, *, task_path, contract_name, forge, solc):
            calls.append(code)
            return scoring.RewardBreakdown(compile_ok=True, abi_ok=True, func_passed=3, func_total=4,
                                           code_sha256="abc")

        scoring._grade_partial = fake_grade  # type: ignore[assignment]
        try:
            with tempfile.TemporaryDirectory() as directory:
                cache_path = Path(directory) / "foundry_cache.jsonl"
                with g6.install_foundry_cache(cache_path):
                    first = scoring._grade_partial(
                        "contract A {}", task_path=ROOT / "tasks" / "x" / "task-1", contract_name="A",
                        forge=ROOT / "forge", solc=ROOT / "solc",
                    )
                    second = scoring._grade_partial(
                        "contract A {}", task_path=ROOT / "tasks" / "x" / "task-1", contract_name="A",
                        forge=ROOT / "forge", solc=ROOT / "solc",
                    )
                self.assertEqual(first.func_passed, second.func_passed)
                self.assertEqual(calls, ["contract A {}"], "the second lookup must be served from the cache")
                self.assertEqual(len(g6.load_jsonl(cache_path)), 1)
        finally:
            scoring._grade_partial = original  # type: ignore[assignment]

    def test_harness_failures_are_not_cached(self) -> None:
        original = scoring._grade_partial
        calls: list[str] = []

        def flaky(code, *, task_path, contract_name, forge, solc):
            calls.append(code)
            return scoring.RewardBreakdown(harness_failure="foundry_timeout")

        scoring._grade_partial = flaky  # type: ignore[assignment]
        try:
            with tempfile.TemporaryDirectory() as directory:
                cache_path = Path(directory) / "foundry_cache.jsonl"
                with g6.install_foundry_cache(cache_path):
                    for _ in range(2):
                        scoring._grade_partial(
                            "contract A {}", task_path=ROOT / "tasks" / "x" / "task-1", contract_name="A",
                            forge=ROOT / "forge", solc=ROOT / "solc",
                        )
                self.assertEqual(len(calls), 2, "a transient harness fault must be retried, not cached")
                self.assertFalse(cache_path.is_file())
        finally:
            scoring._grade_partial = original  # type: ignore[assignment]


class FirewallTests(unittest.TestCase):
    """The held-out split and the security suite are both unreachable from G6's training path."""

    def test_heldout_path_is_refused_by_name(self) -> None:
        with self.assertRaises(g6.HeldoutContamination):
            g6.assert_not_heldout(ROOT / "data" / "heldout.jsonl")
        with self.assertRaises(g6.HeldoutContamination):
            g6.load_split(ROOT / "data" / "heldout.jsonl")
        self.assertEqual(g6.load_split(ROOT / "data" / "train.jsonl").__len__(), g6.TRAIN_PROMPTS)
        self.assertEqual(len(g6.load_split(ROOT / "data" / "val.jsonl")), g6.VAL_PROMPTS)

    def test_security_suite_cannot_be_graded(self) -> None:
        with self.assertRaises(scoring.SecurityFirewallError):
            scoring._assert_functional_suite_only(Path("/tmp") / scoring.SECURITY_SUITE)
        scoring._assert_functional_suite_only(Path("/tmp") / scoring.FUNCTIONAL_SUITE)

    def test_grading_walks_only_the_functional_suite(self) -> None:
        """The one suite a training score compiles is ``Functional.t.sol``: forge and solc are faked, the wiring is real."""
        task_id = g6.load_split(g6.TRAIN_DATASET)[0]["task_id"]
        task_path = next(path for path in (ROOT / "tasks").glob("*/" + task_id))
        contract_name = scoring.task_contract_name(task_path)
        seen: list[str] = []
        resolution = {("contract", "IContract", None, False, (), ())}

        original_run = scoring.foundry._run
        original_signature = scoring.foundry._abi_signature
        original_suite = scoring._run_suite_counts

        def fake_run(command, workspace, deadline):
            if "--version" in command:
                return 0, "solc, the solidity compiler commandline interface\nVersion: 0.8.24+commit.e11b9ed9\n", ""
            if any(str(part).endswith("src/Submission.sol") for part in command):
                # The ABI check reads the artifact forge would have written; write the file the check looks for.
                artifact = Path(workspace) / "out" / "Submission.sol" / f"{contract_name}.json"
                artifact.parent.mkdir(parents=True, exist_ok=True)
                artifact.write_text(json.dumps({"abi": []}), encoding="utf-8")
            return 0, "", ""

        scoring.foundry._run = fake_run  # type: ignore[assignment]
        scoring.foundry._abi_signature = lambda path: resolution  # type: ignore[assignment]

        def spy(suite_path, workspace, forge, flags, deadline):
            seen.append(Path(suite_path).name)
            return 4, 4

        scoring._run_suite_counts = spy  # type: ignore[assignment]
        try:
            breakdown = scoring._grade_partial(
                "// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\ncontract LendingVault {}",
                task_path=task_path,
                contract_name=contract_name,
                forge=g6.FORGE,
                solc=g6.SOLC,
            )
        finally:
            scoring.foundry._run = original_run  # type: ignore[assignment]
            scoring.foundry._abi_signature = original_signature  # type: ignore[assignment]
            scoring._run_suite_counts = original_suite  # type: ignore[assignment]
        self.assertTrue(breakdown.compile_ok)
        self.assertEqual(seen, [scoring.FUNCTIONAL_SUITE])

    def test_no_heldout_literal_outside_the_refusal_helper(self) -> None:
        for module in MODULES:
            for function, value in string_constants(module):
                if "heldout" not in value.lower():
                    continue
                self.assertEqual(
                    function, "assert_not_heldout",
                    f"{module.name}: {value!r} in {function or '<module>'} reaches past the held-out firewall",
                )

    def test_no_security_suite_literal_anywhere_in_the_pipeline(self) -> None:
        for module in MODULES:
            for function, value in string_constants(module):
                self.assertNotIn(
                    "SecurityProperties", value,
                    f"{module.name}: {value!r} in {function or '<module>'} names the security suite",
                )


class TokenDivergenceTests(unittest.TestCase):
    """A residual token-id difference has to be classified, not just counted."""

    class _Tokenizer:
        """Two segmentations of the same text decode identically, like a real BPE re-merge."""

        def decode(self, ids):
            text = "".join(str(value) for value in ids)
            return {"164630": " non", "202121848": " non", "7": "// other"}.get(text, text)

    def test_a_remerge_is_the_same_text(self) -> None:
        rendered = [1, 2, 164630, 236768, 8398]
        engine = [1, 2, 2021, 21848, 236768, 8398]
        report = g6.token_divergence(rendered, engine, self._Tokenizer(), prompt_length=2)
        self.assertEqual(report["first_divergence"], 2)
        self.assertEqual(report["resync_index"], 4)
        self.assertFalse(report["in_prompt"])
        self.assertTrue(report["same_text"])
        self.assertEqual(report["token_delta"], -1)

    def test_a_real_difference_is_not_a_merge(self) -> None:
        rendered = [1, 2, 7, 8]
        engine = [1, 2, 9, 8]
        report = g6.token_divergence(rendered, engine, self._Tokenizer(), prompt_length=1)
        self.assertFalse(report["same_text"])
        self.assertEqual(report["first_divergence"], 2)

    def test_a_prefix_is_reported_as_a_difference(self) -> None:
        report = g6.token_divergence([1, 2, 3], [1, 2], self._Tokenizer(), prompt_length=1)
        self.assertEqual(report["first_divergence"], 2)
        self.assertFalse(report["same_text"])


class ApprovedConfigurationTests(unittest.TestCase):
    """The approved G6 hyperparameters, pinned in code and in the config stage F renders."""

    def test_approved_overrides_are_exact(self) -> None:
        overrides = g6.APPROVED_TRAIN_OVERRIDES
        self.assertEqual(overrides["learning_rate"], 2.0e-05)
        self.assertEqual(overrides["kl_beta"], 0.05)
        self.assertEqual(overrides["warmup_steps"], 2)
        self.assertEqual(overrides["gradient_accumulation_steps"], 8)
        self.assertEqual(overrides["num_train_epochs"], 2.0)
        self.assertEqual(overrides["test_size"], 0.05)
        self.assertEqual(overrides["seed"], 0)
        self.assertEqual(overrides["save_strategy"], "epoch")
        self.assertEqual(overrides["save_total_limit"], 1)

    def test_round_one_serves_the_pinned_hub_revision(self) -> None:
        plan = g6.base_model_plan(1)
        self.assertEqual(plan["kind"], "hub")
        self.assertEqual(plan["revision"], runtime.load_raw()["model"]["model_revision"])

    def test_later_rounds_train_from_the_previous_checkpoint(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            round_dir = Path(directory) / "round_1"
            round_dir.mkdir(parents=True)
            (round_dir / "train_run.json").write_text(
                json.dumps({"checkpoint": {"latest_path": "/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-2"}}),
                encoding="utf-8",
            )
            original = g6.ROUNDS_DIR
            g6.ROUNDS_DIR = Path(directory)
            try:
                plan = g6.base_model_plan(2)
            finally:
                g6.ROUNDS_DIR = original
        self.assertEqual(plan["kind"], "volume")
        self.assertEqual(plan["path"], "/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-2")

    def test_rendered_config_drops_the_hub_revision_for_a_local_checkpoint(self) -> None:
        from scripts import modal_g6_runner as runner

        overrides = {
            **g6.APPROVED_TRAIN_OVERRIDES,
            "model_name_or_path": "/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-2",
        }
        text, meta = runner.render_runtime_config(
            g6.LORA_CONFIG.read_text(encoding="utf-8"),
            overrides,
            source_name=g6.LORA_CONFIG.name,
            drop_keys=["model_revision"],
        )
        self.assertNotIn("model_revision", meta["effective"])
        self.assertNotIn("model_revision:", text)
        self.assertEqual(meta["effective"]["model_name_or_path"], "/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-2")
        for key, value in g6.APPROVED_TRAIN_OVERRIDES.items():
            self.assertEqual(meta["effective"][key], value)


class LayoutTests(unittest.TestCase):
    def test_each_round_owns_its_own_artifacts(self) -> None:
        first, second = g6.round_paths(1), g6.round_paths(2)
        self.assertNotEqual(first.directory, second.directory)
        self.assertEqual(first.curriculum_manifest.name, "curriculum_round_1_manifest.json")
        self.assertEqual(second.metrics.name, "round_2_metrics.jsonl")
        with self.assertRaises(SystemExit):
            g6.round_paths(0)

    def test_val_jobs_are_eighteen_prompts_by_three_seeds(self) -> None:
        jobs = g6.val_jobs([f"task-{index}" for index in range(18)])
        self.assertEqual(len(jobs), 54)
        self.assertEqual(sorted({job["seed"] for job in jobs}), [0, 1, 2])
        self.assertTrue(all(job["sample_idx"] == job["seed"] for job in jobs))

    def test_raw_rollout_artifacts_are_gitignored(self) -> None:
        ignored = (ROOT / ".gitignore").read_text(encoding="utf-8")
        self.assertIn("eval_results/g6_rounds/**/rollout_*.jsonl", ignored)
        self.assertIn("data/offline_grpo_*.jsonl", ignored)


class ArmSelectionTests(unittest.TestCase):
    """Which pinned YAML a round renders, and the reviewed overrides that reach it."""

    def test_round_one_stays_on_the_lora_arm(self) -> None:
        self.assertEqual(g6.resolve_arm(None, 1), "lora")

    def test_rounds_two_and_three_default_to_full_fine_tuning(self) -> None:
        self.assertEqual(g6.resolve_arm(None, 2), "fullft")
        self.assertEqual(g6.resolve_arm(None, 3), "fullft")

    def test_an_explicit_arm_wins_over_the_round_default(self) -> None:
        self.assertEqual(g6.resolve_arm("lora", 3), "lora")
        self.assertEqual(g6.resolve_arm("fullft", 1), "fullft")

    def test_each_arm_pins_its_own_file_image_path_and_learning_rate(self) -> None:
        self.assertEqual(g6.ARM_CONFIGS["lora"]["config"], g6.LORA_CONFIG)
        self.assertEqual(g6.ARM_CONFIGS["fullft"]["config"], g6.FULLFT_CONFIG)
        self.assertEqual(g6.ARM_CONFIGS["lora"]["config_in_image"], "/opt/solbaxbench/offline-grpo-nothink-lora.yaml")
        self.assertEqual(g6.ARM_CONFIGS["fullft"]["config_in_image"], "/opt/solbaxbench/offline-grpo-nothink.yaml")
        self.assertEqual(g6.train_overrides_for_arm("lora")["learning_rate"], 2.0e-05)
        self.assertEqual(g6.train_overrides_for_arm("fullft")["learning_rate"], 2.0e-06)

    def test_the_round_two_and_three_losses_travel_as_overrides(self) -> None:
        overrides = g6.train_overrides_for_arm(
            "fullft", loss_type="grpo", best_completion_emphasis=2.0, epochs=1.0, kl_beta=0.08
        )
        self.assertEqual(overrides["loss_type"], "grpo")
        self.assertEqual(overrides["best_completion_emphasis"], 2.0)
        self.assertEqual(overrides["num_train_epochs"], 1.0)
        self.assertEqual(overrides["kl_beta"], 0.08)
        # Everything else is still the reviewed base, unchanged.
        for key in ("warmup_steps", "gradient_accumulation_steps", "test_size", "seed", "save_total_limit"):
            self.assertEqual(overrides[key], g6.APPROVED_TRAIN_OVERRIDES[key])

    def test_an_emphasis_free_override_set_omits_the_key_entirely(self) -> None:
        overrides = g6.train_overrides_for_arm("lora")
        self.assertNotIn("best_completion_emphasis", overrides)
        self.assertEqual(overrides["loss_type"], "dapo")
        self.assertEqual(overrides["num_train_epochs"], g6.TRAIN_EPOCHS)
        self.assertEqual(overrides["kl_beta"], g6.APPROVED_TRAIN_OVERRIDES["kl_beta"])

    def test_both_pinned_yaml_files_still_hash_to_their_ledger_pins(self) -> None:
        ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
        pinned: dict[str, str] = {}

        def walk(node) -> None:
            if isinstance(node, dict):
                if node.get("sha256") and node.get("path"):
                    pinned[node["path"]] = node["sha256"]
                for value in node.values():
                    walk(value)
            elif isinstance(node, list):
                for value in node:
                    walk(value)

        walk(ledger)
        for config in (g6.LORA_CONFIG, g6.FULLFT_CONFIG):
            relative = str(config.relative_to(ROOT))
            with self.subTest(config=relative):
                self.assertIn(relative, pinned, "the arm's YAML is not a pinned ledger asset")
                self.assertEqual(g6.sha256_file(config), pinned[relative])


class CurriculumFirewallTests(unittest.TestCase):
    """Two datasets may be trained on, and neither is the held-out split or the eval-only extension."""

    def test_the_default_curriculum_is_the_frozen_train_split(self) -> None:
        plan = g6.train_plan()
        self.assertEqual(plan.path, g6.TRAIN_DATASET)
        self.assertEqual(plan.task_count, g6.TRAIN_PROMPTS)
        self.assertEqual(plan.expected_base_rows, g6.EXPECTED_BASE_ROWS)
        self.assertEqual(plan.tasks_roots, g6.TASK_ROOTS)

    def test_the_frozen_train_split_is_still_accepted_by_path(self) -> None:
        plan = g6.train_plan(ROOT / "data" / "train.jsonl")
        self.assertEqual(plan.task_count, g6.TRAIN_PROMPTS)

    def test_the_held_out_split_is_refused_by_name_before_it_is_opened(self) -> None:
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "heldout.jsonl"
            path.write_text("", encoding="utf-8")
            with self.assertRaises(g6.HeldoutContamination):
                g6.train_plan(path)

    def test_a_dataset_inside_the_eval_extension_is_refused_by_path(self) -> None:
        with self.assertRaises(g6.EvalExtensionContamination):
            g6.train_plan(g6.EVAL_EXTENSION_TASKS.parent / "curriculum_probe.jsonl")

    def test_a_row_from_an_eval_extension_family_is_refused_by_family_id(self) -> None:
        families = g6.eval_extension_family_ids()
        self.assertTrue(families, "the eval-only catalog lists no families")
        family = sorted(families)[0]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "curriculum_probe.jsonl"
            path.write_text(
                json.dumps({
                    "task_id": f"{family}-r01",
                    "archetype": family,
                    "prompt": [{"role": "user", "content": "x"}],
                }) + "\n",
                encoding="utf-8",
            )
            with self.assertRaises(g6.EvalExtensionContamination):
                g6.train_plan(path)

    def test_an_eval_task_package_is_refused_by_task_path(self) -> None:
        family = sorted(g6.eval_extension_family_ids())[0]
        packages = sorted((g6.EVAL_EXTENSION_TASKS / family).glob("*/"))
        self.assertTrue(packages, f"{family} holds no admitted package")
        with self.assertRaises(g6.EvalExtensionContamination):
            g6.task_package_path(packages[0].name)

    def test_a_task_id_absent_from_both_roots_is_refused(self) -> None:
        with self.assertRaises(g6.GuardrailViolation):
            g6.task_package_path("no-such-family-t99")


class RoundCliPlanTests(unittest.TestCase):
    """The exact commands Rounds 2 and 3 run with, generated rather than transcribed."""

    def plan(self, round_index: int, dataset: Path) -> dict:
        arm = g6.resolve_arm(None, round_index)
        overrides = g6.train_overrides_for_arm(
            arm, loss_type="grpo", best_completion_emphasis=2.0, epochs=1.0, kl_beta=0.08
        )
        return g6.round_cli_plan(
            round_index=round_index,
            arm=arm,
            dataset=dataset,
            base_model="/mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19",
            overrides=overrides,
        )

    def test_round_two_trains_full_fine_tuning_on_the_tier_one_and_two_curriculum(self) -> None:
        plan = self.plan(2, g6.CURRICULUM_R2)
        self.assertEqual(plan["arm"], "fullft")
        self.assertEqual(plan["config"], "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml")
        self.assertEqual(plan["dataset"], "extensions/realworld_train/curriculum_r2_t1_t2.jsonl")
        self.assertEqual(plan["checkpoint_dir"], "/mnt/halo/checkpoints/g6-fullft-round-2")
        command = plan["command"]
        for fragment in (
            "--round 2",
            "--arm fullft",
            "--train-dataset extensions/realworld_train/curriculum_r2_t1_t2.jsonl",
            "--loss-type grpo",
            "--best-completion-emphasis 2.0",
            "--epochs 1.0",
            "--kl-beta 0.08",
            "--lr 2e-06",
            "--base-model /mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19",
        ):
            self.assertIn(fragment, command)

    def test_round_three_chains_from_round_two_and_uses_the_full_curriculum(self) -> None:
        plan = self.plan(3, g6.CURRICULUM_R3)
        self.assertEqual(plan["round"], 3)
        self.assertEqual(plan["dataset"], "extensions/realworld_train/curriculum_r3_all.jsonl")
        self.assertEqual(plan["checkpoint_dir"], "/mnt/halo/checkpoints/g6-fullft-round-3")
        self.assertIn("--round 3", plan["command"])
        self.assertEqual(plan["overrides"]["kl_beta"], 0.08)
        self.assertEqual(plan["overrides"]["num_train_epochs"], 1.0)

    def test_round_one_keeps_its_lora_file_and_learning_rate_band(self) -> None:
        overrides = g6.train_overrides_for_arm(g6.resolve_arm(None, 1))
        plan = g6.round_cli_plan(
            round_index=1, arm="lora", dataset=g6.TRAIN_DATASET, base_model=None, overrides=overrides
        )
        self.assertEqual(plan["config"], "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml")
        self.assertIn("--lr 2e-05", plan["command"])
        self.assertNotIn("--base-model", plan["command"])
        self.assertEqual(plan["base_model"], "previous round's merged checkpoint")


class ValTruncationTests(unittest.TestCase):
    """The reviewed end-of-turn guardrail: a checkpoint that cannot close a turn is not adopted."""

    def rows(self, truncated: int, total: int = 54) -> list[dict]:
        return [{"task_id": f"t{index}", "finish_reason": "length" if index < truncated else "stop"} for index in range(total)]

    def test_the_limit_is_fifteen_percent(self) -> None:
        self.assertEqual(g6.VAL_TRUNCATION_LIMIT, 0.15)

    def test_eight_of_fifty_four_is_within_the_guardrail(self) -> None:
        report = g6.val_truncation(self.rows(8))
        self.assertEqual(report["truncated"], 8)
        self.assertEqual(report["checked"], 54)
        self.assertTrue(report["within_limit"])

    def test_nine_of_fifty_four_is_refused(self) -> None:
        report = g6.val_truncation(self.rows(9))
        self.assertFalse(report["within_limit"])
        self.assertEqual(report["limit"], 0.15)

    def test_round_ones_rate_would_have_been_refused(self) -> None:
        report = g6.val_truncation(self.rows(32))
        self.assertFalse(report["within_limit"])
        self.assertEqual(len(report["task_ids_truncated"]), 32)

    def test_an_empty_sample_is_not_a_pass(self) -> None:
        self.assertFalse(g6.val_truncation([])["within_limit"])


class CurriculumArtifactTests(unittest.TestCase):
    """The exported curriculum files, when this checkout has run the export."""

    def test_the_exported_round_curricula_start_with_the_frozen_train_split(self) -> None:
        for path in (g6.CURRICULUM_R2, g6.CURRICULUM_R3):
            if not path.is_file():
                self.skipTest(f"{path} has not been exported in this checkout")
            with self.subTest(curriculum=path.name):
                rows = g6.load_jsonl(path)
                v1 = g6.load_jsonl(ROOT / "data" / "train.jsonl")
                self.assertEqual([row["task_id"] for row in rows[: len(v1)]], [row["task_id"] for row in v1])
                plan = g6.train_plan(path)
                self.assertGreaterEqual(plan.task_count, len(v1))
                self.assertEqual(plan.expected_base_rows, plan.task_count * g6.G)

    def test_the_round_two_curriculum_is_a_prefix_of_the_round_three_one(self) -> None:
        if not (g6.CURRICULUM_R2.is_file() and g6.CURRICULUM_R3.is_file()):
            self.skipTest("the curricula have not been exported in this checkout")
        low = {row["task_id"] for row in g6.load_jsonl(g6.CURRICULUM_R2)}
        high = {row["task_id"] for row in g6.load_jsonl(g6.CURRICULUM_R3)}
        self.assertTrue(low <= high)
        self.assertTrue(all(
            row["difficulty_tier"] in (1, 2)
            for row in g6.load_jsonl(g6.CURRICULUM_R2)
            if row.get("source") == "realworld_train_baseten"
        ))


if __name__ == "__main__":  # pragma: no cover - pytest collects this module
    unittest.main()
