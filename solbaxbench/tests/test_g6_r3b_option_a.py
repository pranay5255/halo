"""Unit tests for G6 Option A (Round 3b Gentle FullFT Polish + R2/R3 Linear Weight Soup)."""

from __future__ import annotations

import json
from pathlib import Path
import tempfile
import unittest

from scripts import finalize_g6_selection as fin
from scripts import modal_g6_soup as soup
from scripts import run_g6_r3b_option_a as opt_a


def _make_row(prompt_text: str, rewards: list[float]) -> dict:
    return {
        "prompt": [{"role": "user", "content": prompt_text}],
        "completions": [[{"role": "assistant", "content": f"<CODE>contract C{i} {{}}</CODE>"}] for i in range(len(rewards))],
        "rewards": rewards,
    }


class TestRound3bDatasetFilter(unittest.TestCase):
    def test_keeps_groups_with_at_least_two_compiling_completions(self) -> None:
        r_keep = _make_row("prompt keep", [0.0, 0.25, 1.5, 0.0])
        r_drop = _make_row("prompt drop", [0.0, 0.25, 0.0, 0.0])
        r_drop0 = _make_row("prompt zero", [0.0, 0.0, 0.0, 0.0])
        identity = {
            opt_a.prompt_digest(r_keep["prompt"]): {"task_id": "eth-vault-b01", "archetype": "eth-vault", "split": "train"},
            opt_a.prompt_digest(r_drop["prompt"]): {"task_id": "eth-vault-b02", "archetype": "eth-vault", "split": "train"},
            opt_a.prompt_digest(r_drop0["prompt"]): {"task_id": "eth-vault-b03", "archetype": "eth-vault", "split": "train"},
        }
        kept, report = opt_a.filter_round3_dataset(
            [r_keep, r_drop, r_drop0],
            identity=identity,
            min_compiling=2,
            allowed_task_ids=["eth-vault-b01", "eth-vault-b02", "eth-vault-b03"],
            eval_family_ids=["rw-milestone-escrow-payout"],
            expected_groups=1,
            expected_completions=4,
        )
        self.assertEqual(len(kept), 1)
        self.assertEqual(kept[0]["rewards"], [0.0, 0.25, 1.5, 0.0])
        self.assertEqual(report["before"]["groups"], 3)
        self.assertEqual(report["after"]["groups"], 1)
        self.assertEqual(report["after"]["completions"], 4)

    def test_firewall_rejects_heldout_and_eval_realworld_families(self) -> None:
        row_h = _make_row("heldout prompt", [0.25, 0.5, 1.0, 1.5])
        id_h = {
            opt_a.prompt_digest(row_h["prompt"]): {
                "task_id": "merkle-airdrop-h01",
                "archetype": "merkle-airdrop",
                "split": "heldout",
            }
        }
        with self.assertRaises(opt_a.GuardrailViolation):
            opt_a.filter_round3_dataset([row_h], identity=id_h, min_compiling=2)

        row_rw = _make_row("eval rw prompt", [0.25, 0.5, 1.0, 1.5])
        id_rw = {
            opt_a.prompt_digest(row_rw["prompt"]): {
                "task_id": "rw-milestone-escrow-payout-r01",
                "archetype": "rw-milestone-escrow-payout",
                "split": "realworld",
            }
        }
        with self.assertRaises(opt_a.GuardrailViolation):
            opt_a.filter_round3_dataset(
                [row_rw],
                identity=id_rw,
                min_compiling=2,
                eval_family_ids=["rw-milestone-escrow-payout"],
            )

    def test_firewall_rejects_unknown_provenance(self) -> None:
        row = _make_row("mystery prompt", [0.5, 1.0])
        with self.assertRaises(opt_a.GuardrailViolation):
            opt_a.filter_round3_dataset([row], identity={}, min_compiling=2)


class TestRound3bOverridesAndAudit(unittest.TestCase):
    def test_exact_r3b_runtime_overrides_and_halo_schema(self) -> None:
        overrides = opt_a.training_overrides()
        self.assertEqual(overrides["model_name_or_path"], opt_a.R2_CHECKPOINT)
        self.assertEqual(overrides["dataset"], [opt_a.R3B_DATASET_REMOTE])
        self.assertEqual(overrides["output_dir"], opt_a.R3B_OUTPUT_DIR)
        self.assertEqual(overrides["loss_type"], "grpo")
        self.assertEqual(overrides["best_completion_emphasis"], 2.0)
        self.assertEqual(overrides["num_train_epochs"], 1.0)
        self.assertAlmostEqual(overrides["learning_rate"], 6.0e-7)
        self.assertAlmostEqual(overrides["kl_beta"], 0.12)
        self.assertEqual(overrides["warmup_steps"], 2)
        self.assertEqual(overrides["gradient_accumulation_steps"], 8)
        self.assertEqual(opt_a.R3B_DROP_KEYS, ("model_revision",))

        rendered_text, effective, audit = opt_a.render_and_audit(overrides)
        self.assertNotIn("model_revision", effective)
        self.assertNotIn("model_revision:", rendered_text)
        self.assertEqual(audit.get("unknown_keys"), [])
        self.assertEqual(audit.get("key_count"), 42)

    def test_soup_plan_weights_sum_to_one(self) -> None:
        plan = opt_a.soup_plan()
        self.assertAlmostEqual(plan["left_weight"], 0.70)
        self.assertAlmostEqual(plan["right_weight"], 0.30)
        self.assertAlmostEqual(plan["left_weight"] + plan["right_weight"], 1.0)
        self.assertIn("checkpoint-26", plan["left"])
        self.assertIn("checkpoint-31", plan["right"])
        self.assertGreater(soup.cpu_cost_usd(60.0), 0.0)


class TestFinalizeSelectionRecognizesOptionA(unittest.TestCase):
    def test_arm_and_metric_specs_include_r3b_and_soup(self) -> None:
        arm_ids = [row[0] for row in fin.ARM_SPECS]
        self.assertIn("r3b_fullft", arm_ids)
        self.assertIn("r2_r3_soup_70_30", arm_ids)
        soup_spec = next(row for row in fin.ARM_SPECS if row[0] == "r2_r3_soup_70_30")
        self.assertIsNone(soup_spec[5])

        metric_ids = [row[0] for row in fin.METRIC_SPECS]
        self.assertIn("r3b_fullft", metric_ids)
        self.assertIn("r2_r3_soup_70_30", metric_ids)
        soup_metric = next(row for row in fin.METRIC_SPECS if row[0] == "r2_r3_soup_70_30")
        self.assertIsNone(soup_metric[2])
        self.assertIsNone(soup_metric[3])

    def test_candidate_val_entry_handles_none_guardrails(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            summary_path = Path(tmp) / "summary.json"
            samples_path = Path(tmp) / "samples.jsonl"
            samples_path.write_text("", encoding="utf-8")
            summary_path.write_text(
                json.dumps(
                    {
                        "model": opt_a.SOUP_CHECKPOINT,
                        "overall": {
                            "samples": 54,
                            "valid_episodes": 54,
                            "invalid_episodes": 0,
                            "compile_rate": 0.6,
                            "abi_ok_rate": 0.6,
                            "func_pass@1": 0.45,
                            "sec_pass@1": 0.44,
                            "sec_given_func": 0.977,
                            "suite_compile_error_count": 1,
                            "failure_counts": {"truncated_answer": 1},
                        },
                        "per_seed": {
                            "0": {"compile_rate": 0.6, "func_pass@1": 0.44, "sec_pass@1": 0.44},
                            "1": {"compile_rate": 0.6, "func_pass@1": 0.44, "sec_pass@1": 0.44},
                            "2": {"compile_rate": 0.6, "func_pass@1": 0.47, "sec_pass@1": 0.44},
                        },
                    }
                ),
                encoding="utf-8",
            )
            # Patch REPO_ROOT relative_to safely via a path under REPO_ROOT if needed
            entry_guard_none = {
                "arm_id": "r2_r3_soup_70_30",
                "checkpoint": opt_a.SOUP_CHECKPOINT,
                "compile_rate": 0.6,
                "abi_ok_rate": 0.6,
                "func_pass@1": 0.45,
                "sec_pass@1": 0.44,
                "sec_given_func": 0.977,
                "truncated_rate": 1 / 54,
            }
            base_entry = {**entry_guard_none, "arm_id": "base"}
            curve = fin._build_training_curve(
                [base_entry, entry_guard_none],
                {"cap_usd": 50.0, "total_spent_usd": 25.0, "remaining_usd": 25.0, "within_cap": True, "entries": []},
            )
            soup_traj = next(t for t in curve["trajectories"] if t["arm_id"] == "r2_r3_soup_70_30")
            self.assertTrue(soup_traj["merged_not_trained"])
            self.assertEqual(soup_traj["steps_logged"], 0)
            self.assertEqual(soup_traj["checkpoint"], opt_a.SOUP_CHECKPOINT)


if __name__ == "__main__":
    unittest.main()
