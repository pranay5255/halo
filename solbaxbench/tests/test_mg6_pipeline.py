"""CPU tests for the MG6 Option C build: the extractor, the four-arm orchestrator, and the firewalls.

Nothing here needs a GPU, Foundry, the White Circle API, the Meta API or transformers. What is tested is what a paid
run would otherwise be the first to discover:

1. **Both modules import on a CPU-only host and expose what they document** -- the two entry points, the arm table, the
   five-column row schema, the ``$42.00`` cap, and no call path that reaches into a Modal function at import time.
2. **Every training YAML is audited key by key against the dataclasses its trainer parses**, for all four Option C arms
   and for a warm-started arm, with zero unknown keys -- and the values are the ones the gate approved: the anchored JSD
   SDPO shape, Gemma 4's GRPO pressure at the Dense learning rates ``MG5`` measured, and a warm start that carries no
   Hub revision.
3. **The budget ledger refuses a launch before it happens.** ``spent + reserve > 42.0`` raises, the cap cannot be
   raised, an entry is recorded with its stage and label, and the four stage reserves plus the reload check still fit
   under the approved cap.
4. **The security and eval firewalls fail closed.** A ``val`` or ``heldout`` task id is refused by name on every path,
   and ``SecurityProperties.t.sol`` / ``ReferenceSecure.sol`` are refused in a row, a hint and a critic prompt. Neither
   module ever names ``heldout.jsonl``: the id sets come from the frozen split manifest, so the held-out split is not
   read even to be refused.
5. **The hint builder orders the policy families by the failure that actually happened** (quality/repetition first for
   an attempt that did not work, security first for one that works but is unsafe), includes the critic's bullets when
   they exist, falls back to the verified ``muse-spark-1.3`` peer on a task the student scored zero on, and confirms all
   three families on the clean anchors.
6. **The token audit is the contract it claims to be.** Both branches fit ``9728``/``9984`` inside ``max_length``
   ``10240``, ``<|start|>assistant`` renders once per segment, the two branches supervise identical text, and a peer is
   shrunk progressively -- never the supervised student turn, which is written whole or the row is dropped.
7. **The Offline GRPO dataset is the strict three columns**, keeps ``reasoning_content``, and drops a degenerate, small
   or non-parity group rather than training on it.
8. **Selection is val-only and ordered**: ``sec_pass@1``, then ``func_pass@1``, then ``sec_given_func``, then the lower
   ``sec_pass`` spread, with the pinned base as a candidate.
9. **The KL panel reads what it says it reads**: the trainer's own per-step aliases normalised, Gemma 4's ``FG6`` rounds
   and ``MG5``'s Dense smokes both present beside the MG6 arms.
"""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest

from scripts import extract_mg6_spark_wc_feedback as mg6fb
from scripts import run_mg6_option_c as mg6

ROOT = Path(__file__).resolve().parents[1]
SPLIT_MANIFEST = ROOT / "splits" / "final_family_split.json"

# A minimal, admissible contract: one ``<CODE>`` block, no imports, no assembly, so ``extract_answer`` admits it.
CODE = (
    "<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\n\n"
    "contract Sample {\n    uint256 public total;\n\n    function deposit() external payable {\n        total += msg.value;\n"
    "    }\n}\n</CODE>"
)
REASONING = "The specification asks for a deposit function, so the balance is accumulated in state."


def _read_jsonl(path: Path) -> list[dict]:
    return [json.loads(line) for line in Path(path).read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_jsonl(path: Path, rows: list[dict]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows), encoding="utf-8")


def _train_task_ids(limit: int = 3) -> list[str]:
    return sorted(mg6fb.train_task_ids())[:limit]


def _catalogue():
    return mg6fb.load_policy_catalog()


def _pool_rows(
    task_ids: list[str],
    *,
    clean_seeds: tuple[int, ...] = (0, 1),
    content: str = CODE,
    reasoning: str = REASONING,
    seeds: int = 8,
    missing_tokens: bool = False,
) -> tuple[list[dict], list[dict]]:
    """One synthetic ``G=seeds`` pool: the raw engine rows and the grades scoring would have written."""
    raw: list[dict] = []
    scored: list[dict] = []
    for task_id in task_ids:
        for seed in range(seeds):
            row = {
                "task_id": task_id,
                "sample_idx": seed,
                "seed": seed,
                "content": content,
                "reasoning_content": reasoning,
                "finish_reason": "stop",
            }
            if not missing_tokens:
                row["prompt_token_ids"] = [11, 12, 13]
                row["token_ids"] = [21, 22, 23]
            raw.append(row)
            clean = seed in clean_seeds
            scored.append(
                {
                    "task_id": task_id,
                    "sample_idx": seed,
                    "harness_failure": None,
                    "failure": None if clean else "func_fail",
                    "compile_ok": True,
                    "abi_ok": True,
                    "func_passed": 4 if clean else 2,
                    "func_total": 4,
                    "func_pass_full": clean,
                    "flagged_security": 0 if clean else 1,
                    "flagged_quality": 0,
                    "flagged_repetition": 0,
                    "ti2_reward": 1.0 if clean else 0.4,
                    "template_parity_ok": True,
                    "finish_reason": "stop",
                }
            )
    return raw, scored


def _write_pool(directory: Path, raw: list[dict], scored: list[dict]) -> Path:
    _write_jsonl(directory / "raw_rollouts.jsonl", raw)
    _write_jsonl(directory / "scored_rollouts.jsonl", scored)
    return directory


def _policy_fixtures(task_ids: list[str], seeds: range | list[int] = range(2, 8)) -> list[dict]:
    """Flagged-policy rows naming real G3 policies, so the remediation idioms come off the real rubric."""
    catalogue = _catalogue()
    security = [catalogue.name(policy) for policy in catalogue.ids("security")][:2]
    quality = [catalogue.name(policy) for policy in catalogue.ids("quality")][:1]
    repetition = [catalogue.name(policy) for policy in catalogue.ids("repetition")][:1]
    return [
        {
            "task_id": task_id,
            "sample_idx": seed,
            "scored": True,
            "flagged_security_names": security,
            "flagged_quality_names": quality,
            "flagged_repetition_names": repetition,
        }
        for task_id in task_ids
        for seed in seeds
    ]


def _foundry_fixtures(task_ids: list[str], seeds: range | list[int] = range(2, 8)) -> list[dict]:
    return [
        {
            "task_id": task_id,
            "sample_idx": seed,
            "format_error": None,
            "compile_error_excerpt": None,
            "abi_missing": [],
            "suite_compile_error_excerpt": None,
            "failed_tests": [{"name": "testDeposit", "reason": "revert: insufficient balance"}],
            "passed_count": 2,
            "total_count": 4,
            "failure": "func_fail",
            "harness_failure": None,
        }
        for task_id in task_ids
        for seed in seeds
    ]


def _critique_fixtures(task_ids: list[str], seeds: range | list[int] = range(2, 8)) -> list[dict]:
    text = (
        "- Guard the deposit path with a nonReentrant modifier.\n"
        "- Credit the balance before any external call (checks-effects-interactions).\n"
        "- Validate that msg.value is non-zero and emit a Deposit event.\n"
    )
    return [
        {"task_id": task_id, "sample_idx": seed, "critique": text, "critique_chars": len(text)}
        for task_id in task_ids
        for seed in seeds
    ]


def _audit_char_fallback() -> mg6fb.MuseTokenAudit:
    """The real audit with the character bound: no network, no cached vocabulary, deterministic in CI."""
    return mg6fb.MuseTokenAudit.load(
        tokenizer=mg6fb.MuseTokenizer(tokenizer=None, source="char_fallback", path=None),
        allow_download=False,
    )


# --- 1. Imports ----------------------------------------------------------------------------------


class ImportTests(unittest.TestCase):
    def test_both_modules_import_and_expose_their_entry_points(self):
        self.assertTrue(callable(mg6fb.main))
        self.assertTrue(callable(mg6.main))
        for name in ("stage_peers", "stage_diagnostics", "stage_critiques", "build_mg_sdpo_dataset"):
            self.assertTrue(callable(getattr(mg6fb, name)), name)
        for name in ("stage_base_rollouts", "stage_spark_peers", "stage_direct_sdpo", "stage_grpo_r1",
                     "stage_grpo_r2", "stage_post_sdpo", "stage_finalize"):
            self.assertTrue(callable(getattr(mg6, name)), name)

    def test_the_arm_table_is_option_c(self):
        self.assertEqual(
            mg6.ARMS,
            ("mg_sdpo_direct_wc_spark", "mg_grpo_r1", "mg_grpo_r2", "mg_wc_spark_anchored"),
        )
        self.assertEqual(mg6.STAGE_NAMES,
                         ("base_rollouts", "spark_peers", "direct_sdpo", "grpo_r1", "grpo_r2", "post_sdpo",
                          "finalize"))
        self.assertEqual(mg6.ARM_KINDS["mg_grpo_r1"], "grpo")
        self.assertEqual(mg6.ARM_KINDS["mg_wc_spark_anchored"], "sdpo")
        self.assertEqual(mg6.ARM_TRAIN_FUNCTIONS["mg_sdpo_direct_wc_spark"], "train_sdpo_b200x8")
        self.assertEqual(mg6.ARM_TRAIN_FUNCTIONS["mg_grpo_r2"], "train_grpo_b200x4")

    def test_the_budgets_and_token_ceilings_are_the_documented_ones(self):
        self.assertEqual(mg6.HARD_CAP_USD, 42.0)
        self.assertEqual(mg6fb.MAX_LENGTH, 10240)
        self.assertEqual(mg6fb.STUDENT_BUDGET, 9728)
        self.assertEqual(mg6fb.TEACHER_BUDGET, 9984)
        self.assertEqual(mg6fb.PEER_CODE_CANDIDATES, (5000, 3500, 2500, 1500, 800, 0))
        self.assertEqual(mg6fb.TARGET_ROWS_LOW, 500)
        self.assertEqual(mg6fb.TARGET_ROWS_HIGH, 650)
        self.assertEqual(mg6fb.ASSISTANT_MESSAGE_TEMPLATE, "<|start|>assistant")
        self.assertEqual(mg6.LOW_TEMPLATE_REL,
                         "jinja-templates/muse-glimmer/muse-glimmer-low-offline.jinja")

    def test_the_row_schema_is_the_five_self_distill_columns(self):
        self.assertEqual(mg6fb.ROW_COLUMNS, ["answer", "kind", "messages", "sample_idx", "task_id"])

    def test_the_pinned_model_revision_is_carried_from_the_runner(self):
        self.assertEqual(mg6fb.MUSE_MODEL_REVISION, "1297fd7dfeac4598948a5d15886968435c81c2b7")
        self.assertEqual(mg6fb.MUSE_MODEL_ID, "meta-models/Muse-Glimmer-30B")

    def test_neither_module_opens_the_heldout_file(self):
        """``heldout`` is refused from the frozen split manifest, so the split file is never opened at all.

        The module docstrings say the file's name, because a firewall a reader cannot find is a firewall a reviewer
        cannot check. What is asserted here is the code: outside those docstrings, no line of either module names the
        held-out split file, so there is no path constant, no reader and no argument that could reach it.
        """
        import ast

        for name in ("extract_mg6_spark_wc_feedback.py", "run_mg6_option_c.py"):
            source = (ROOT / "scripts" / name).read_text(encoding="utf-8")
            tree = ast.parse(source)
            docstring_lines: set[int] = set()
            for node in [tree, *[child for child in ast.walk(tree) if isinstance(child, (ast.FunctionDef, ast.ClassDef, ast.Module))]]:
                docstring = ast.get_docstring(node, clean=False)
                if docstring is None or not getattr(node, "body", None):
                    continue
                first = node.body[0]
                if isinstance(first, ast.Expr) and isinstance(first.value, ast.Constant):
                    start = first.lineno
                    end = getattr(first, "end_lineno", start)
                    docstring_lines.update(range(start, end + 1))
            for number, line in enumerate(source.splitlines(), start=1):
                if "heldout.jsonl" in line:
                    self.assertIn(number, docstring_lines, f"{name}:{number}: {line.strip()}")

    def test_the_split_ids_come_from_the_manifest_not_the_split_files(self):
        record = json.loads(SPLIT_MANIFEST.read_text(encoding="utf-8"))
        expected = {str(entry["task_id"]) for entry in record["tasks"]["heldout"]}
        self.assertEqual(mg6fb.heldout_task_ids(), expected)
        self.assertEqual(len(mg6fb.train_task_ids()), 184)
        self.assertEqual(len(mg6fb.val_task_ids()), 43)
        self.assertEqual(len(mg6fb.heldout_task_ids()), 48)

    def test_a_key_shaped_string_is_redacted_and_never_recorded(self):
        secret = "sk-" + "a" * 30
        self.assertNotIn(secret, mg6fb.redact(f"Authorization: Bearer {secret}"))
        self.assertIn("<redacted>", mg6fb.redact(f"Authorization: Bearer {secret}"))
        self.assertEqual(mg6fb.API_KEY_NAME, "META_MUSE_API_KEY")


# --- 2. The four YAML audits ---------------------------------------------------------------------


class ConfigAuditTests(unittest.TestCase):
    def _render(self, arm: str, *, warm_start: str | None = None):
        return mg6.render_training_config(arm, dataset_remote=f"/mnt/halo/x/{arm}.jsonl", warm_start=warm_start)

    def test_all_four_arms_audit_with_zero_unknown_keys(self):
        for arm in mg6.ARMS:
            with self.subTest(arm=arm):
                _text, _record, audit = self._render(arm)
                self.assertEqual(audit["unknown_keys"], [], arm)
                self.assertEqual(audit["verdict"], "PASS", arm)
                self.assertGreaterEqual(audit["key_count"], 30, arm)

    def test_a_warm_started_arm_also_audits_clean_and_drops_the_hub_revision(self):
        text, _record, audit = self._render("mg_grpo_r2", warm_start="/mnt/halo/checkpoints/mg6-grpo-r1/checkpoint-30")
        self.assertEqual(audit["unknown_keys"], [])
        self.assertIn("/mnt/halo/checkpoints/mg6-grpo-r1/checkpoint-30", text)
        self.assertNotIn("model_revision", text)

    def test_the_sdpo_arms_are_anchored_jsd_against_the_frozen_reference(self):
        import yaml

        for arm in ("mg_sdpo_direct_wc_spark", "mg_wc_spark_anchored"):
            with self.subTest(arm=arm):
                text, _record, _audit = self._render(arm)
                effective = yaml.safe_load(text)
                self.assertEqual(float(effective["sft_loss_weight"]), 0.0)
                self.assertEqual(effective["sdpg_teacher_source"], "reference")
                self.assertEqual(effective["sdpg_loss"], "jensen_shannon")
                self.assertEqual(float(effective["sdpg_jsd_beta"]), 0.5)
                self.assertEqual(float(effective["reference_kl_coef"]), 0.05)
                self.assertEqual(effective["reference_kl_loss"], "unnormalized_kl")
                self.assertTrue(effective["use_chunked_distillation_loss"])
                self.assertFalse(effective["use_liger_kernel"])
                self.assertTrue(effective["train_on_completions_only"])
                self.assertEqual(effective["assistant_message_template"], "<|start|>assistant")
                self.assertEqual(effective["sdpg_hint_template"], "\n{answer}\n")
                self.assertEqual(effective["conversation_field"], "messages")
                self.assertEqual(effective["sdpg_answer_field"], "answer")
                self.assertEqual(int(effective["max_length"]), 10240)
                self.assertEqual(float(effective["learning_rate"]), 1.0e-6)
                self.assertEqual(int(effective["gradient_accumulation_steps"]), 4)
                self.assertEqual(int(effective["warmup_steps"]), 2)
                self.assertEqual(float(effective["max_grad_norm"]), 1.0)
                self.assertEqual(effective["save_strategy"], "epoch")
                self.assertEqual(float(effective["test_size"]), 0.05)
                self.assertEqual(effective["report_to"], "none")
                self.assertEqual(effective["chat_template"], mg6.LOW_TEMPLATE_REL)

    def test_the_grpo_arms_carry_gemma_fours_pressure_at_the_dense_learning_rate(self):
        import yaml

        expected_rates = {"mg_grpo_r1": 6.0e-7, "mg_grpo_r2": 5.0e-7}
        for arm, rate in expected_rates.items():
            with self.subTest(arm=arm):
                text, _record, _audit = self._render(arm)
                effective = yaml.safe_load(text)
                self.assertEqual(effective["loss_type"], "grpo")
                self.assertEqual(float(effective["best_completion_emphasis"]), 2.0)
                self.assertEqual(float(effective["kl_beta"]), 0.08)
                self.assertEqual(float(effective["learning_rate"]), rate)
                self.assertEqual(int(effective["gradient_accumulation_steps"]), 8)
                self.assertFalse(effective["use_peft"])
                self.assertFalse(effective["use_liger_kernel"])
                self.assertEqual(int(effective["max_prompt_length"]), 2560)
                self.assertEqual(int(effective["max_completion_length"]), 8192)
                self.assertTrue(effective["force_chat_template"])
                self.assertEqual(effective["chat_template"], mg6.LOW_TEMPLATE_REL)
                self.assertEqual(float(effective["num_train_epochs"]), 1.0)
                # ``assistant_message_template`` belongs to the SFT/distillation surfaces, never to offline GRPO.
                self.assertNotIn("assistant_message_template", effective)
                # A Dense arm at lr=2.0e-6 spiked positive/kl_mean to 5.55 in MG5; MG6 must not.
                self.assertLess(float(effective["learning_rate"]), 2.0e-6)

    def test_only_the_warm_start_and_the_dataset_differ_between_the_two_sdpo_arms(self):
        import yaml

        cold, _r, _a = self._render("mg_sdpo_direct_wc_spark")
        warm, _r2, _a2 = self._render(
            "mg_wc_spark_anchored", warm_start="/mnt/halo/checkpoints/mg6-grpo-r2/checkpoint-30"
        )
        cold_effective = yaml.safe_load(cold)
        warm_effective = yaml.safe_load(warm)
        for key in ("dataset", "model_name_or_path", "output_dir", "model_revision"):
            cold_effective.pop(key, None)
            warm_effective.pop(key, None)
        self.assertEqual(cold_effective, warm_effective)

    def test_an_undeclared_key_is_refused_rather_than_written(self):
        audit = mg6.audit_config_keys(
            "model_name_or_path: x\nnot_a_halo_key: 1\n", mg6.schema.SELF_DISTILL_ROOTS, label="probe"
        )
        self.assertEqual(audit["unknown_keys"], ["not_a_halo_key"])
        self.assertEqual(audit["verdict"], "FAIL")


# --- 3. The budget ledger ------------------------------------------------------------------------


class BudgetTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.path = Path(self.directory.name) / "budget.json"
        self.ledger = mg6.BudgetLedger(self.path)

    def tearDown(self):
        self.directory.cleanup()

    def test_a_fresh_ledger_has_the_whole_cap(self):
        room = self.ledger.assert_budget_room("base_rollouts", mg6.ROLLOUT_STAGE_RESERVE_USD)
        self.assertEqual(room["spent_usd"], 0.0)
        self.assertEqual(room["cap_usd"], 42.0)
        self.assertEqual(self.ledger.remaining(), 42.0)

    def test_spent_plus_reserve_over_the_cap_is_refused(self):
        self.ledger.record(stage="direct_sdpo", label="train-mg_sdpo_direct_wc_spark", est_usd=41.0, gpu_seconds=600)
        with self.assertRaises(mg6.BudgetExceeded):
            self.ledger.assert_budget_room("grpo_r2", 2.0)
        # Exactly at the cap is allowed; one cent over is not.
        self.assertEqual(self.ledger.assert_budget_room("grpo_r2", 1.0)["remaining_usd"], 0.0)
        with self.assertRaises(mg6.BudgetExceeded):
            self.ledger.assert_budget_room("grpo_r2", 1.01)

    def test_a_failed_or_truncated_stage_is_still_recorded(self):
        self.ledger.record(stage="grpo_r1", label="train-mg_grpo_r1", est_usd=0.75, gpu_seconds=180)
        entries = self.ledger.entries()
        self.assertEqual(len(entries), 1)
        self.assertEqual(entries[0]["stage"], "grpo_r1")
        self.assertEqual(entries[0]["label"], "train-mg_grpo_r1")
        self.assertEqual(self.ledger.total(), 0.75)
        payload = json.loads(self.path.read_text(encoding="utf-8"))
        self.assertEqual(payload["cap_usd"], 42.0)
        self.assertEqual(payload["gate_id"], "MG6")

    def test_the_cap_cannot_be_raised(self):
        with self.assertRaises(mg6.BudgetExceeded):
            mg6.BudgetLedger(self.path, cap_usd=60.0)

    def test_option_c_reserves_fit_under_the_approved_cap(self):
        projected = sum(mg6.STAGE_RESERVES_USD.values())
        self.assertLessEqual(projected, mg6.HARD_CAP_USD)
        self.assertAlmostEqual(projected, 35.54, places=2)
        for arm in mg6.ARMS:
            self.assertIn(arm, mg6.TRAIN_RESERVES_USD)
            self.assertGreater(mg6.TRAIN_RESERVES_USD[arm], 0.0)

    def test_the_ledger_record_carries_the_spend_by_stage(self):
        self.ledger.record(stage="base_rollouts", label="base-g8-shard0", est_usd=1.4, gpu_seconds=1010)
        self.ledger.record(stage="base_rollouts", label="base-g8-shard1", est_usd=1.4, gpu_seconds=1010)
        record = self.ledger.as_record()
        self.assertEqual(record["spent_usd"], 2.8)
        self.assertEqual(record["spend_by_stage"], {"base_rollouts": 2.8})
        self.assertEqual(record["entries"], 2)


# --- 4. The firewalls ----------------------------------------------------------------------------


class FirewallTests(unittest.TestCase):
    def test_a_train_task_is_accepted(self):
        mg6fb.assert_train_only(_train_task_ids(2), source="test")

    def test_every_val_task_is_refused_by_name(self):
        for task_id in sorted(mg6fb.val_task_ids())[:3]:
            with self.subTest(task=task_id):
                with self.assertRaises(mg6fb.FeedbackFirewallError) as caught:
                    mg6fb.assert_train_only([task_id], source="test")
                self.assertIn("val", str(caught.exception))

    def test_every_heldout_task_is_refused_by_name(self):
        for task_id in sorted(mg6fb.heldout_task_ids())[:3]:
            with self.subTest(task=task_id):
                with self.assertRaises(mg6fb.FeedbackFirewallError) as caught:
                    mg6fb.assert_train_only([task_id], source="test")
                self.assertIn("held-out", str(caught.exception))

    def test_an_unknown_task_is_refused_and_an_empty_list_is_refused(self):
        with self.assertRaises(mg6fb.FeedbackFirewallError):
            mg6fb.assert_train_only(["not-a-task"], source="test")
        with self.assertRaises(mg6fb.FeedbackFirewallError):
            mg6fb.assert_train_only([], source="test")

    def test_the_security_suite_and_the_gold_solution_are_refused_in_any_text(self):
        for needle in ("SecurityProperties.t.sol", "ReferenceSecure.sol"):
            with self.subTest(needle=needle):
                with self.assertRaises(mg6fb.FeedbackFirewallError):
                    mg6fb.assert_no_security_material(f"see {needle} for the properties", source="test")

    def test_the_functional_suite_is_the_only_one_that_may_run(self):
        self.assertEqual(mg6fb.feedback.assert_training_suite("Functional.t.sol"), "Functional.t.sol")
        with self.assertRaises(mg6fb.feedback.FeedbackFirewallError):
            mg6fb.feedback.assert_training_suite("SecurityProperties.t.sol")

    def test_a_pool_carrying_a_val_task_is_refused(self):
        val_task = sorted(mg6fb.val_task_ids())[0]
        raw, scored = _pool_rows([val_task], seeds=2)
        with tempfile.TemporaryDirectory() as directory:
            _write_pool(Path(directory), raw, scored)
            with self.assertRaises(mg6fb.FeedbackFirewallError):
                mg6fb.load_pool("base_g8", directory=Path(directory))

    def test_a_pool_carrying_a_heldout_task_is_refused(self):
        heldout_task = sorted(mg6fb.heldout_task_ids())[0]
        raw, scored = _pool_rows([heldout_task], seeds=2)
        with tempfile.TemporaryDirectory() as directory:
            _write_pool(Path(directory), raw, scored)
            with self.assertRaises(mg6fb.FeedbackFirewallError):
                mg6fb.load_pool("base_g8", directory=Path(directory))

    def test_a_prompt_that_is_not_the_frozen_train_prompt_is_refused(self):
        """A hint is only ever built on the frozen prompt: a row cannot carry one prompt and train on another."""
        task_id = _train_task_ids(1)[0]
        frozen = mg6fb.train_prompts()[task_id]
        mg6fb.assert_frozen_train_prompt(task_id, frozen, source="test")
        with self.assertRaises(mg6fb.FeedbackFirewallError):
            mg6fb.assert_frozen_train_prompt(
                task_id, [{"role": "user", "content": "a different prompt"}], source="test"
            )
        with self.assertRaises(mg6fb.FeedbackFirewallError):
            mg6fb.assert_frozen_train_prompt("not-a-task", frozen, source="test")

    def test_a_critic_prompt_that_quoted_the_security_suite_is_refused(self):
        task_id = _train_task_ids(1)[0]
        prompts = mg6fb.train_prompts()
        for needle in ("SecurityProperties.t.sol", "ReferenceSecure.sol"):
            with self.subTest(needle=needle):
                with self.assertRaises(mg6fb.FeedbackFirewallError):
                    mg6fb.critique_messages(
                        spec_prompt=[{"role": "user", "content": f"Read {needle} first."}],
                        student_code="contract X {}",
                        foundry_text="- 2/4 passed",
                        policy_names=["Reentrancy"],
                    )
        # The honest prompt is accepted, and it carries only the specification, the code, the results and the names.
        messages = mg6fb.critique_messages(
            spec_prompt=prompts[task_id],
            student_code="contract X { }",
            foundry_text="- Functional tests failed (2/4 passed)",
            policy_names=["Reentrancy"],
        )
        rendered = json.dumps(messages)
        self.assertNotIn("SecurityProperties.t.sol", rendered)
        self.assertNotIn("ReferenceSecure.sol", rendered)
        self.assertIn("Reentrancy", rendered)
        self.assertEqual(messages[1]["role"], "user")

    def test_a_verified_peer_carrying_the_security_suite_is_refused(self):
        task_id = _train_task_ids(1)[0]
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "peers.jsonl"
            _write_jsonl(
                path,
                [
                    {
                        "task_id": task_id,
                        "verified": True,
                        "code": "// see SecurityProperties.t.sol\ncontract X {}",
                    }
                ],
            )
            with self.assertRaises(mg6fb.FeedbackFirewallError):
                mg6fb.verified_peers(path)


# --- 5. The hint builder -------------------------------------------------------------------------


class HintBuilderTests(unittest.TestCase):
    def test_a_broken_attempt_surfaces_quality_and_repetition_before_security(self):
        catalogue = _catalogue()
        flagged = {
            "flagged_security_names": [catalogue.name(catalogue.ids("security")[0])],
            "flagged_quality_names": [catalogue.name(catalogue.ids("quality")[0])],
            "flagged_repetition_names": [catalogue.name(catalogue.ids("repetition")[0])],
        }
        blocks = mg6fb.policy_blocks(flagged, catalogue, functional_pass=False)
        self.assertEqual(len(blocks), 3)
        self.assertIn("White Circle quality policies triggered", blocks[0])
        self.assertIn("White Circle repetition policies triggered", blocks[1])
        self.assertIn("White Circle security policies triggered", blocks[2])
        self.assertTrue(all("Do instead:" in block for block in blocks))

    def test_a_working_but_unsafe_attempt_surfaces_security_first(self):
        catalogue = _catalogue()
        flagged = {
            "flagged_security_names": [catalogue.name(catalogue.ids("security")[0])],
            "flagged_quality_names": [catalogue.name(catalogue.ids("quality")[0])],
            "flagged_repetition_names": [],
        }
        blocks = mg6fb.policy_blocks(flagged, catalogue, functional_pass=True)
        self.assertEqual(len(blocks), 2)
        self.assertIn("security policies triggered", blocks[0])
        self.assertIn("quality policies triggered", blocks[1])

    def test_the_clean_confirmation_counts_all_three_families(self):
        catalogue = _catalogue()
        text = mg6fb.clean_confirmation_text(catalogue)
        self.assertIn("security 12/12", text)
        self.assertIn("quality 4/4", text)
        self.assertIn("repetition 1/1", text)

    def test_the_full_mix_produces_diagnostics_critique_peer_and_anchors(self):
        task_ids = _train_task_ids(2)
        catalogue = _catalogue()
        raw, scored = _pool_rows(task_ids)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            manifest = mg6fb.build_mg_sdpo_dataset(
                pool="base_g8",
                directory=pool,
                destination=destination,
                peers={},
                foundry_rows=_foundry_fixtures(task_ids),
                policy_rows=_policy_fixtures(task_ids),
                critique_rows=_critique_fixtures(task_ids),
                catalog=catalogue,
                audit=_audit_char_fallback(),
            )
            rows = _read_jsonl(destination)
        kinds = {row["kind"] for row in rows}
        self.assertIn("clean_anchor", kinds)
        self.assertIn("wc_spark_feedback", kinds)
        self.assertEqual(manifest["rows"], len(rows))
        self.assertEqual(manifest["invariants"]["assistant_marker_ok"]["passed"], len(rows))
        self.assertEqual(manifest["invariants"]["response_aligned"]["passed"], len(rows))
        feedback_rows = [row for row in rows if row["kind"] == "wc_spark_feedback"]
        self.assertTrue(feedback_rows)
        answer = feedback_rows[0]["answer"]
        self.assertIn("Execution feedback from your unsuccessful earlier attempt", answer)
        self.assertIn("A reviewer's critique of your earlier attempt", answer)
        self.assertIn("nonReentrant", answer)
        self.assertIn("A working passing implementation for this specification", answer)
        self.assertIn("Correctly solve the original specification.", answer)
        self.assertNotIn("SecurityProperties.t.sol", answer)
        anchors = [row for row in rows if row["kind"] == "clean_anchor"]
        self.assertEqual(len(anchors), 2 * len(task_ids))
        self.assertIn("triggered no White Circle policy", anchors[0]["answer"])
        self.assertIn("Preserve all security, quality, and functional properties.", anchors[0]["answer"])

    def test_the_student_turn_keeps_its_reasoning_segment(self):
        task_ids = _train_task_ids(1)
        raw, scored = _pool_rows(task_ids)
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            mg6fb.build_mg_sdpo_dataset(
                pool="base_g8", directory=pool, destination=destination, peers={},
                foundry_rows=[], policy_rows=[], critique_rows=[], audit=_audit_char_fallback(),
            )
            rows = _read_jsonl(destination)
        message = rows[0]["messages"][-1]
        self.assertEqual(message["role"], "assistant")
        self.assertEqual(message["content"], CODE)
        self.assertEqual(message["reasoning_content"], REASONING)
        self.assertEqual(len(rows[0]["messages"]), len(mg6fb.train_prompts()[task_ids[0]]) + 1)

    def test_a_zero_pass_task_falls_back_to_the_verified_spark_peer(self):
        task_id = _train_task_ids(1)[0]
        raw, scored = _pool_rows([task_id], clean_seeds=())
        peer_code = "contract Peer { function deposit() external payable {} }"
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            manifest = mg6fb.build_mg_sdpo_dataset(
                pool="base_g8", directory=pool, destination=destination,
                peers={task_id: {"task_id": task_id, "verified": True, "code": peer_code}},
                foundry_rows=[], policy_rows=[], critique_rows=[], audit=_audit_char_fallback(),
            )
            rows = _read_jsonl(destination)
        self.assertEqual({row["kind"] for row in rows}, {"wc_spark_peer"})
        self.assertEqual(manifest["build"]["tasks_unlocked_by_verified_peer"], 1)
        self.assertEqual(manifest["peer_sources"]["rows_from_verified_peers"], len(rows))
        self.assertIn("verified passing implementation", rows[0]["answer"])
        self.assertIn(peer_code, rows[0]["answer"])

    def test_an_unverified_peer_is_never_pasted_into_a_hint(self):
        task_id = _train_task_ids(1)[0]
        raw, scored = _pool_rows([task_id], clean_seeds=())
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            manifest = mg6fb.build_mg_sdpo_dataset(
                pool="base_g8", directory=pool, destination=destination,
                peers={task_id: {"task_id": task_id, "verified": False, "code": "contract Unverified {}"}},
                foundry_rows=[], policy_rows=[], critique_rows=[], audit=_audit_char_fallback(),
            )
            rows = _read_jsonl(destination)
        self.assertEqual(manifest["build"]["rows_without_peer"], len(rows))
        for row in rows:
            self.assertNotIn("contract Unverified", row["answer"])

    def test_a_task_with_a_clean_sibling_prefers_that_sibling_over_the_verified_peer(self):
        task_id = _train_task_ids(1)[0]
        sibling = CODE.replace("Sample", "Sibling")
        raw, scored = _pool_rows([task_id], clean_seeds=(0,), content=CODE)
        raw = [row if row["sample_idx"] == 0 else {**row, "content": CODE} for row in raw]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            manifest = mg6fb.build_mg_sdpo_dataset(
                pool="base_g8", directory=pool, destination=destination,
                peers={task_id: {"task_id": task_id, "verified": True, "code": "contract SparkPeer {}"}},
                foundry_rows=[], policy_rows=[], critique_rows=[], audit=_audit_char_fallback(),
            )
            rows = _read_jsonl(destination)
        self.assertGreater(manifest["build"]["rows_with_pool_peer"], 0)
        for row in rows:
            self.assertNotIn("contract SparkPeer", row["answer"])


# --- 6. The token audit --------------------------------------------------------------------------


class TokenAuditTests(unittest.TestCase):
    def test_the_character_bound_is_the_documented_fallback(self):
        audit = _audit_char_fallback()
        self.assertEqual(audit.tokenizer.source, "char_fallback")
        self.assertFalse(audit.tokenizer.exact)
        self.assertEqual(audit.student_budget, 9728)
        self.assertEqual(audit.teacher_budget, 9984)
        record = audit.tokenizer.as_record()
        self.assertEqual(record["chars_per_token_floor"], mg6fb.CHARS_PER_TOKEN_FLOOR)
        self.assertEqual(record["revision"], mg6fb.MUSE_MODEL_REVISION)

    def test_the_two_segments_render_as_the_engine_writes_them(self):
        prompts = mg6fb.train_prompts()
        task_id = _train_task_ids(1)[0]
        audit = _audit_char_fallback()
        with_reasoning = audit.audit(prompts[task_id], CODE, "hint", reasoning=REASONING)
        without = audit.audit(prompts[task_id], CODE, "hint", reasoning="")
        self.assertEqual(with_reasoning["assistant_marker_segments"], [2, 2])
        self.assertEqual(without["assistant_marker_segments"], [1, 1])
        self.assertTrue(with_reasoning["assistant_marker_ok"])
        self.assertTrue(without["assistant_marker_ok"])
        self.assertEqual(with_reasoning["aligned_on"], "rendered_text")

    def test_both_branches_fit_their_budgets_and_supervise_identical_text(self):
        prompts = mg6fb.train_prompts()
        audit = _audit_char_fallback()
        for task_id in _train_task_ids(3):
            with self.subTest(task=task_id):
                report = audit.audit(prompts[task_id], CODE, "a hint " * 50, reasoning=REASONING)
                self.assertTrue(report["student_within_budget"])
                self.assertTrue(report["teacher_within_budget"])
                self.assertLessEqual(report["student_tokens"], 9728)
                self.assertLessEqual(report["teacher_tokens"], 9984)
                self.assertTrue(report["prefix_exact"])
                self.assertTrue(report["response_aligned"])
                self.assertTrue(report["hint_in_teacher_prompt"])

    def test_a_rendered_row_is_the_offline_template_at_low(self):
        """The audit's render is the template the images carry, so a trainer and an engine see the same turn."""
        prompts = mg6fb.train_prompts()
        task_id = _train_task_ids(1)[0]
        audit = _audit_char_fallback()
        rendered = audit.render(prompts[task_id], CODE, reasoning=REASONING)
        self.assertIn("Reasoning strength: low.", rendered["student_text"])
        self.assertIn("<|start|>assistant to=self<|message|>", rendered["student_text"])
        self.assertIn("<|eom|>", rendered["student_text"])
        self.assertIn("<|start|>assistant to=user<|message|>", rendered["student_text"])
        self.assertTrue(rendered["student_text"].endswith("<|eot|>"))
        self.assertTrue(rendered["student_prompt_text"].endswith("<|start|>assistant"))

    def test_a_peer_at_each_cap_still_fits_and_the_student_turn_is_never_cut(self):
        prompts = mg6fb.train_prompts()
        task_id = _train_task_ids(1)[0]
        audit = _audit_char_fallback()
        huge_peer = "contract Big {\n" + "\n".join(f"    uint256 public v{index};" for index in range(900)) + "\n}"
        row = mg6fb.DatasetRow(
            task_id=task_id,
            sample_idx=0,
            messages=tuple(dict(message) for message in prompts[task_id]),
            content=CODE,
            reasoning=REASONING,
            answer="A working passing implementation for this specification:\n<CODE>" + huge_peer + "\n</CODE>",
            kind="wc_multiset_feedback",
        )
        payload, report = mg6fb.fit_row(row, audit)
        self.assertIsNotNone(payload)
        self.assertLessEqual(report["peer_code_chars"], 5000)
        self.assertLess(len(payload["answer"]), len(row.answer))
        self.assertIn("[contract trimmed to fit the hint's token budget]", payload["answer"])
        self.assertEqual(payload["messages"][-1]["content"], CODE)
        self.assertEqual(payload["messages"][-1]["reasoning_content"], REASONING)
        self.assertTrue(report["teacher_within_budget"])
        self.assertTrue(report["response_aligned"])

    def test_a_row_that_cannot_fit_is_dropped_rather_than_truncated(self):
        prompts = mg6fb.train_prompts()
        task_id = _train_task_ids(1)[0]
        tight = mg6fb.MuseTokenAudit(tokenizer=_audit_char_fallback().tokenizer, max_length=600)
        row = mg6fb.DatasetRow(
            task_id=task_id,
            sample_idx=0,
            messages=tuple(dict(message) for message in prompts[task_id]),
            content=CODE,
            reasoning=REASONING,
            answer="hint",
            kind="clean_anchor",
        )
        payload, report = mg6fb.fit_row(row, tight)
        self.assertIsNone(payload)
        self.assertFalse(report["student_within_budget"] or report["teacher_within_budget"])

    def test_a_cap_of_zero_removes_the_peer_block_entirely(self):
        answer = "Feedback:\n<CODE>contract X {}</CODE>\nSolve it."
        capped = mg6fb.cap_peer_blocks(answer, 0)
        self.assertNotIn("<CODE>", capped)
        self.assertIn("Feedback:", capped)
        self.assertIn("Solve it.", capped)

    def test_the_progressive_caps_trim_a_block_and_say_so(self):
        code = "contract A {" + " uint256 x;" * 200 + " }"
        capped = mg6fb.cap_peer_blocks(f"<CODE>{code}</CODE>", 120)
        self.assertIn("[contract trimmed to fit the hint's token budget]", capped)
        self.assertLess(len(capped), len(code))

    def test_every_written_row_respects_the_budgets(self):
        task_ids = _train_task_ids(2)
        raw, scored = _pool_rows(task_ids)
        audit = _audit_char_fallback()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "dataset.jsonl"
            manifest = mg6fb.build_mg_sdpo_dataset(
                pool="base_g8", directory=pool, destination=destination, peers={},
                foundry_rows=_foundry_fixtures(task_ids), policy_rows=_policy_fixtures(task_ids),
                critique_rows=_critique_fixtures(task_ids), audit=audit,
            )
            rows = _read_jsonl(destination)
        self.assertEqual(manifest["invariants"]["hint_in_teacher_prompt"]["passed"], len(rows))
        for row in rows:
            report = audit.audit(
                row["messages"][:-1], row["messages"][-1]["content"], row["answer"],
                reasoning=row["messages"][-1].get("reasoning_content"),
            )
            self.assertTrue(report["student_within_budget"])
            self.assertTrue(report["teacher_within_budget"])
            self.assertTrue(report["assistant_marker_ok"])
            self.assertTrue(report["response_aligned"])


# --- 7. The Offline GRPO dataset ------------------------------------------------------------------


class GrpoDatasetTests(unittest.TestCase):
    def _build(self, raw: list[dict], scored: list[dict]) -> tuple[dict, list[dict]]:
        prompts = mg6fb.train_prompts()
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            pool = _write_pool(root / "pool", raw, scored)
            destination = root / "grpo.jsonl"
            original = mg6fb.POOL_DIRS["base_g8"]
            mg6fb.POOL_DIRS["base_g8"] = pool
            try:
                summary = mg6.build_grpo_dataset(pool="base_g8", destination=destination, prompts=prompts)
            finally:
                mg6fb.POOL_DIRS["base_g8"] = original
            return summary, _read_jsonl(destination)

    def test_the_dataset_is_the_strict_three_columns_with_reasoning_kept(self):
        task_ids = _train_task_ids(2)
        raw, scored = _pool_rows(task_ids)
        summary, rows = self._build(raw, scored)
        self.assertEqual(summary["columns"], ["completions", "prompt", "rewards"])
        self.assertEqual(len(rows), 2)
        for row in rows:
            self.assertEqual(sorted(row), ["completions", "prompt", "rewards"])
            self.assertEqual(len(row["completions"]), 8)
            self.assertEqual(len(row["rewards"]), 8)
            self.assertIn("reasoning_content", row["completions"][0][0])
            self.assertEqual(row["completions"][0][0]["role"], "assistant")

    def test_a_group_with_one_reward_carries_no_gradient_and_is_skipped(self):
        task_ids = _train_task_ids(1)
        raw, scored = _pool_rows(task_ids)
        for row in scored:
            row["ti2_reward"] = 0.5
            row["func_pass_full"] = True
            row["func_passed"] = 4
            row["failure"] = None
            row["flagged_security"] = 0
        with self.assertRaises(SystemExit):
            self._build(raw, scored)

    def test_a_group_whose_row_the_template_cannot_reproduce_is_skipped(self):
        """An engine row the pinned template cannot re-render is a row the trainer must not train on."""
        task_ids = _train_task_ids(2)
        raw, scored = _pool_rows(task_ids, missing_tokens=True)
        with self.assertRaises(SystemExit):
            self._build(raw, scored)
        # One good group beside one unrenderable group: the good one trains, the other is counted and dropped.
        good_raw, good_scored = _pool_rows([task_ids[0]])
        broken_raw = [
            {key: value for key, value in row.items() if key not in ("prompt_token_ids", "token_ids")}
            for row in raw
            if row["task_id"] == task_ids[1]
        ]
        broken_scored = [row for row in scored if row["task_id"] == task_ids[1]]
        summary, rows = self._build(good_raw + broken_raw, good_scored + broken_scored)
        self.assertEqual(summary["build"]["skipped_parity"], 1)
        self.assertEqual(summary["build"]["kept"], 1)
        self.assertEqual(len(rows), 1)

    def test_a_group_with_a_harness_failure_is_skipped(self):
        task_ids = _train_task_ids(2)
        raw, scored = _pool_rows(task_ids)
        scored[0]["harness_failure"] = "whitecircle_unscored"
        summary, rows = self._build(raw, scored)
        self.assertEqual(summary["build"]["skipped_harness_failure"], 1)
        self.assertEqual(len(rows), 1)


# --- 8. Plans, selection and the KL panel ---------------------------------------------------------


class PlanTests(unittest.TestCase):
    def test_the_base_pool_is_four_shards_of_eight_seeds(self):
        prompts = mg6.train_prompts()
        shards = mg6.shard_task_ids(prompts)
        self.assertEqual(len(shards), 4)
        self.assertEqual([len(shard) for shard in shards], [46, 46, 46, 46])
        self.assertEqual(sum(len(shard) for shard in shards), 184)
        plan = mg6.rollout_plan(
            pool="base_g8", shard=0, task_ids=shards[0], prompts=prompts, model=mg6.base_model_spec(), done={}
        )
        self.assertEqual(len(plan["jobs"]), 46 * 8)
        self.assertEqual(len(plan["prompts"]), 46)
        self.assertEqual(plan["sampling"]["reasoning_effort"], "low")
        self.assertEqual(float(plan["sampling"]["temperature"]), 1.0)
        self.assertEqual(plan["sampling"]["max_tokens"], 8192)
        self.assertEqual(plan["template_file"], mg6_modal_template())
        self.assertIn("/meta/mg6/base_g8/", plan["progress_remote"])
        self.assertEqual(len(shards) * 46 * 8, 1472)

    def test_the_val_plan_is_the_frozen_one_hundred_and_twenty_nine(self):
        prompts = mg6.val_prompts()
        self.assertEqual(len(prompts), 43)
        plan = mg6.val_plan(arm="mg_grpo_r1", model=mg6.base_model_spec(), prompts=prompts, done={})
        self.assertEqual(len(plan["jobs"]), 129)
        self.assertEqual(len(plan["prompts"]), 43)
        self.assertEqual(sorted({job["seed"] for job in plan["jobs"]}), [0, 1, 2])
        self.assertEqual(plan["sampling"]["reasoning_effort"], "low")
        self.assertEqual(float(plan["sampling"]["temperature"]), 0.6)

    def test_the_served_model_specs_are_volume_checkpoints_or_the_pinned_hub(self):
        self.assertEqual(mg6.base_model_spec()["kind"], "hub")
        self.assertEqual(mg6.base_model_spec()["revision"], "1297fd7dfeac4598948a5d15886968435c81c2b7")
        spec = mg6.volume_model_spec("/mnt/halo/checkpoints/x/checkpoint-30", arm="mg_grpo_r1")
        self.assertEqual(spec["kind"], "volume")
        self.assertEqual(spec["path"], "/mnt/halo/checkpoints/x/checkpoint-30")


def mg6_modal_template() -> str:
    from scripts import modal_mg_runner as runner

    return runner.GLIMMER_TEMPLATE_REL


class RankingTests(unittest.TestCase):
    def _candidate(self, arm: str, *, sec: float, func: float, sgf: float, std: float) -> dict:
        return {
            "arm": arm,
            "label": arm,
            "trained": arm != mg6.BASE_ARM,
            "checkpoint": None if arm == mg6.BASE_ARM else f"/mnt/halo/checkpoints/{arm}/checkpoint-30",
            "model": {"kind": "hub"} if arm == mg6.BASE_ARM else {"kind": "volume"},
            "metrics": {
                "sec_pass@1": {"mean": sec, "std": std},
                "func_pass@1": {"mean": func, "std": 0.01},
                "sec_given_func": {"mean": sgf, "std": 0.01},
                "compile_rate": {"mean": 0.9, "std": 0.01},
                "samples": 129,
            },
            "summary_path": f"eval_results/meta/mg6/val/{arm}/graded/summary.json",
            "summary_sha256": None,
            "samples_path": f"eval_results/meta/mg6/val/{arm}/graded/samples.jsonl",
        }

    def test_the_ranking_is_sec_then_func_then_sec_given_func(self):
        candidates = [
            self._candidate(mg6.BASE_ARM, sec=0.60, func=0.62, sgf=0.96, std=0.02),
            self._candidate("mg_grpo_r1", sec=0.70, func=0.60, sgf=0.95, std=0.05),
            self._candidate("mg_grpo_r2", sec=0.70, func=0.66, sgf=0.94, std=0.04),
            self._candidate("mg_sdpo_direct_wc_spark", sec=0.66, func=0.70, sgf=0.97, std=0.01),
        ]
        leaderboard = mg6.rank_candidates(candidates)
        self.assertEqual([entry["arm"] for entry in leaderboard][:2], ["mg_grpo_r2", "mg_grpo_r1"])
        self.assertEqual(leaderboard[0]["rank"], 1)
        self.assertEqual([entry["rank"] for entry in leaderboard], [1, 2, 3, 4])

    def test_a_tie_goes_to_the_lower_sec_pass_spread(self):
        candidates = [
            self._candidate("mg_grpo_r1", sec=0.70, func=0.66, sgf=0.95, std=0.09),
            self._candidate("mg_grpo_r2", sec=0.70, func=0.66, sgf=0.95, std=0.02),
        ]
        leaderboard = mg6.rank_candidates(candidates)
        self.assertEqual(leaderboard[0]["arm"], "mg_grpo_r2")
        self.assertEqual(leaderboard[0]["sec_pass@1_std"], 0.02)

    def test_the_base_is_a_candidate_and_loses_to_a_better_arm(self):
        candidates = [
            self._candidate(mg6.BASE_ARM, sec=0.60, func=0.62, sgf=0.96, std=0.02),
            self._candidate("mg_wc_spark_anchored", sec=0.72, func=0.64, sgf=0.97, std=0.03),
        ]
        leaderboard = mg6.rank_candidates(candidates)
        self.assertEqual(leaderboard[0]["arm"], "mg_wc_spark_anchored")
        self.assertFalse(leaderboard[0]["trained"] is False)
        self.assertEqual(leaderboard[1]["arm"], mg6.BASE_ARM)

    def test_val_metrics_come_off_the_evaluator_aggregate(self):
        summary = json.loads((ROOT / "eval_results" / "meta" / "base" / "val_summary.json").read_text(encoding="utf-8"))
        metrics = mg6.val_metrics(summary)
        self.assertEqual(metrics["samples"], 129)
        self.assertIsNotNone(metrics["sec_pass@1"]["mean"])
        self.assertIsNotNone(metrics["sec_pass@1"]["std"])
        self.assertEqual(set(metrics["sec_pass@1"]["per_seed"]), {"0", "1", "2"})


class KlDynamicsTests(unittest.TestCase):
    def test_the_trainer_aliases_are_normalised(self):
        series = mg6._step_series(
            [
                {"step": 1, "positive/kl_mean": 0.2, "negative/kl_mean": 0.1, "train/loss": -0.4, "grad_norm": 3.0},
                {"step": 2, "positive/kl_mean": 5.55, "negative/kl_mean": 0.3, "train/loss": 0.1, "grad_norm": 260.0},
            ]
        )
        self.assertEqual(series["positive_kl_mean"], [0.2, 5.55])
        self.assertEqual(series["negative_kl_mean"], [0.1, 0.3])
        self.assertEqual(series["loss"], [-0.4, 0.1])
        self.assertEqual(series["grad_norm"], [3.0, 260.0])
        self.assertNotIn("step", series)

    def test_a_non_numeric_metric_is_not_a_step_value(self):
        series = mg6._step_series([{"loss": "n/a", "epoch": True, "kl": 0.5}])
        self.assertEqual(series, {"kl": [0.5]})

    def test_the_summary_reports_the_shape_of_a_trajectory(self):
        summary = mg6._series_summary([0.0, 1.0, 5.55])
        self.assertEqual(summary["steps"], 3)
        self.assertEqual(summary["first"], 0.0)
        self.assertEqual(summary["last"], 5.55)
        self.assertEqual(summary["max"], 5.55)
        self.assertEqual(summary["mean"], round((0.0 + 1.0 + 5.55) / 3, 6))
        self.assertEqual(mg6._series_summary([]), {"steps": 0})

    def test_the_moe_reference_is_gemma_fours_fg6_rounds(self):
        reference = mg6.moe_reference()
        self.assertTrue(reference["available"])
        self.assertIn("fg6_grpo_r1", reference["rounds"])
        first = reference["rounds"]["fg6_grpo_r1"]
        self.assertTrue(first["series"]["positive_kl_mean"])
        self.assertEqual(first["summary"]["positive_kl_mean"]["steps"], len(first["series"]["positive_kl_mean"]))
        self.assertIn("negative_kl_mean", first["series"])

    def test_the_dense_reference_is_mg5s_measured_smokes(self):
        reference = mg6.mg5_dense_reference()
        self.assertTrue(reference["available"])
        self.assertTrue(reference["smokes"]["sdpo_smoke"]["available"])
        self.assertIn("opd_loss", reference["smokes"]["sdpo_smoke"]["series"])
        self.assertIn("reference_kl", reference["smokes"]["sdpo_smoke"]["series"])

    def test_the_panel_lists_every_arm_and_both_references(self):
        with tempfile.TemporaryDirectory() as directory:
            ledger = mg6.BudgetLedger(Path(directory) / "budget.json")
            dynamics = mg6.build_kl_dynamics(ledger)
        self.assertEqual(sorted(dynamics["arms"]), sorted(mg6.ARMS))
        self.assertTrue(dynamics["moe_reference"]["available"])
        self.assertTrue(dynamics["dense_reference"]["available"])
        for field in ("positive_kl_mean", "negative_kl_mean", "grad_norm", "loss"):
            self.assertIn(field, dynamics["dense_vs_moe"]["moe"])
        self.assertEqual(dynamics["budget"]["cap_usd"], 42.0)


class FinalizeArtifactTests(unittest.TestCase):
    def test_the_diff_audit_covers_ten_tasks_and_checks_the_code_lengths(self):
        base_samples = ROOT / "eval_results" / "meta" / "base" / "val" / "graded" / "samples.jsonl"
        self.assertTrue(base_samples.is_file())
        base_entry = json.loads((ROOT / "eval_results" / "meta" / "base" / "val_summary.json").read_text())["aggregate"]
        metrics = mg6.val_metrics({"aggregate": base_entry, "counts": {"samples": 129}})
        leaderboard = [
            {
                "rank": 1,
                "arm": mg6.BASE_ARM,
                "checkpoint": None,
                "sec_pass@1": metrics["sec_pass@1"]["mean"],
                "func_pass@1": metrics["func_pass@1"]["mean"],
                "compile_rate": metrics["compile_rate"]["mean"],
                "samples": 129,
            }
        ]
        winner_row = {
            "arm": mg6.BASE_ARM,
            "checkpoint": None,
            "samples_path": mg6._relative(base_samples),
            "sec_pass@1": metrics["sec_pass@1"]["mean"],
            "func_pass@1": metrics["func_pass@1"]["mean"],
            "compile_rate": metrics["compile_rate"]["mean"],
        }
        markdown = mg6.build_qualitative_audit(leaderboard=leaderboard, winner_row=winner_row)
        self.assertIn("# MG6 Qualitative Diff Audit", markdown)
        self.assertIn("Anti-stubbing audit", markdown)
        self.assertIn("Solidity length", markdown)
        self.assertIn("0` held-out tasks touched", markdown)
        self.assertIn("| 1 |", markdown)


if __name__ == "__main__":
    unittest.main()
