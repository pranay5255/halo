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
import unittest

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
        self.assertEqual(g6.BUDGET_USD, 25.0)
        self.assertEqual(sorted(g6.STAGE_RESERVE_USD), ["A", "C", "F", "G"])
        self.assertTrue(all(reserve > 0 for reserve in g6.STAGE_RESERVE_USD.values()))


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


if __name__ == "__main__":  # pragma: no cover - pytest collects this module
    unittest.main()
