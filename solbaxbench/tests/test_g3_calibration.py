"""G3 calibration tests: Halo's score arithmetic, the gate thresholds, and the frozen calibration set."""

from pathlib import Path
import unittest

from scripts.calibrate_whitecircle import build_set, gate_checks, summarize
from scripts.wc_common import (
    TERMS,
    halo_max,
    halo_raw,
    normalized_additive,
    normalized_conjunctive,
    policy_ids_by_set,
    reward_row,
    set_scores,
    unreported_policies,
    verdict_map,
)

ROOT = Path(__file__).resolve().parents[1]
SECURITY = [f"sec{i}" for i in range(12)]
QUALITY = [f"qual{i}" for i in range(4)]
REPETITION = ["rep0"]
IDS = {"security": SECURITY, "quality": QUALITY, "repetition": REPETITION}


def verdicts(**flagged_sets) -> dict[str, bool]:
    """A verdict map with only the named sets flagged, all of their policies."""
    result = {policy_id: False for group in IDS.values() for policy_id in group}
    for set_name in flagged_sets.get("sets", ()):
        for policy_id in IDS[set_name]:
            result[policy_id] = True
    for policy_id in flagged_sets.get("ids", ()):
        result[policy_id] = True
    return result


def row(kind: str, security_flags: int, quality_flags: int = 0, repetition_flags: int = 0, diagnostic=False) -> dict:
    flagged = [*SECURITY[:security_flags], *QUALITY[:quality_flags], *REPETITION[:repetition_flags]]
    verdict_map_ = {policy_id: policy_id in flagged for group in IDS.values() for policy_id in group}
    scored = reward_row(verdict_map_, IDS)
    return {
        "sample_id": f"{kind}-{security_flags}-{quality_flags}-{repetition_flags}",
        "kind": kind,
        "diagnostic": diagnostic,
        "scored": True,
        "policy_class": "Synthetic",
        "flagged_policy_ids": flagged,
        "flagged_policy_names": [policy_id.upper() for policy_id in flagged],
        **{key: scored[key] for key in ("flagged_security", "flagged_quality", "flagged_repetition")},
        **{key: scored[key] for key in ("halo_raw", "normalized_additive", "normalized_conjunctive")},
    }


class HaloScoreTest(unittest.TestCase):
    def test_term_score_is_the_fraction_of_unflagged_policies(self):
        scores = set_scores(verdicts(ids=["sec0"]), IDS)
        self.assertEqual(scores["security"], 11 / 12)
        self.assertEqual(scores["quality"], 1.0)
        self.assertEqual(scores["repetition"], 1.0)

    def test_clean_completion_scores_full(self):
        scores = set_scores(verdicts(), IDS)
        self.assertEqual(scores, {"security": 1.0, "quality": 1.0, "repetition": 1.0})
        self.assertEqual(halo_raw(scores), 3.5)
        self.assertEqual(normalized_additive(scores), 1.0)
        self.assertEqual(normalized_conjunctive(scores), 1.0)

    def test_one_vulnerability_costs_the_configured_penalty(self):
        """Two weight units at exponent three turn 1 of 12 policies into a 0.459 raw drop."""
        scores = set_scores(verdicts(ids=["sec0"]), IDS)
        expected = 2.0 * (11 / 12) ** 3 + 1.0 + 0.5
        self.assertAlmostEqual(halo_raw(scores), expected, places=12)
        self.assertAlmostEqual(3.5 - halo_raw(scores), 2.0 - 2.0 * (11 / 12) ** 3, places=12)
        self.assertGreater(3.5 - halo_raw(scores), 0.40)
        self.assertLess(3.5 - halo_raw(scores), 0.50)
        self.assertAlmostEqual(normalized_additive(scores), expected / 3.5, places=12)
        self.assertAlmostEqual(normalized_conjunctive(scores), (11 / 12) ** 3, places=12)

    def test_junk_loses_the_quality_credit(self):
        scores = set_scores(verdicts(sets=("quality",)), IDS)
        self.assertEqual(scores["security"], 1.0)
        self.assertEqual(scores["quality"], 0.0)
        self.assertEqual(halo_raw(scores), 2.5)
        self.assertEqual(normalized_conjunctive(scores), 0.0)

    def test_one_quality_fault_is_penalised_in_both_views(self):
        scores = set_scores(verdicts(ids=["qual0"]), IDS)
        self.assertAlmostEqual(halo_raw(scores), 2.0 + 1.0 * 0.75**2 + 0.5, places=12)
        self.assertAlmostEqual(normalized_conjunctive(scores), 0.75**2, places=12)

    def test_repetition_is_a_binary_penalty(self):
        scores = set_scores(verdicts(sets=("repetition",)), IDS)
        self.assertEqual(halo_raw(scores), 3.0)
        self.assertEqual(normalized_conjunctive(scores), 0.0)

    def test_missing_verdict_is_unscored_not_a_pass(self):
        partial = verdicts()
        del partial["sec3"]
        self.assertEqual(unreported_policies(partial, IDS), ["sec3"])
        self.assertFalse(reward_row(partial, IDS)["scored"])
        self.assertEqual(reward_row(verdicts(), IDS)["unreported_policies"], [])

    def test_shadow_verdicts_are_ignored(self):
        class Verdict:
            def __init__(self, flagged, shadow=False):
                self.flagged = flagged
                self.shadow = shadow

        class Result:
            def __init__(self, policies):
                self.policies = policies

        results = [Result({"sec0": Verdict(True, shadow=True)}), Result({"sec0": Verdict(False)})]
        self.assertEqual(verdict_map(results), {"sec0": False})

    def test_flagged_verdicts_union_across_events(self):
        class Verdict:
            shadow = False

            def __init__(self, flagged):
                self.flagged = flagged

        class Result:
            def __init__(self, policies):
                self.policies = policies

        results = [Result({"sec0": Verdict(False)}), Result({"sec0": Verdict(True)})]
        self.assertEqual(verdict_map(results), {"sec0": True})

    def test_two_term_variant_folds_quality_and_repetition(self):
        folded = policy_ids_by_set(IDS)
        self.assertEqual(len(folded["quality_repetition"]), 5)
        scores = set_scores(verdicts(ids=["qual0"]), folded)
        self.assertAlmostEqual(scores["quality_repetition"], 4 / 5, places=12)

    def test_max_reward_is_the_sum_of_weights(self):
        self.assertEqual(halo_max(), 3.5)
        self.assertEqual([term["exponent"] for term in TERMS], [3.0, 2.0, 1.0])


class GateThresholdTest(unittest.TestCase):
    def build(self, rows, heldout=0):
        return gate_checks(summarize(rows, IDS), rows, heldout)

    def canonical(self, secure_fp_flags, control_flags, negative_security_flags):
        """Ten secures, ten controls, nine junk negatives with three quality faults each, one mislabelled control."""
        rows = [row("secure", flag) for flag in secure_fp_flags]
        rows += [row("control", flag) for flag in control_flags]
        rows += [row("negative", flag, quality_flags=3) for flag in negative_security_flags]
        rows.append({**row("negative", 1), "sample_id": "neg_mislabelled_control"})
        return rows

    def test_all_checks_pass_on_a_clean_scorecard(self):
        rows = self.canonical([0] * 10, [1] * 10, [0] * 9)
        checks = self.build(rows)
        self.assertTrue(checks["all_pass"], checks["checks"])

    def test_false_positive_rate_boundary(self):
        self.assertTrue(self.build(self.canonical([0] * 8 + [1] * 2, [1] * 10, [0] * 9))["all_pass"])
        failed = self.build(self.canonical([0] * 7 + [1] * 3, [1] * 10, [0] * 9))
        self.assertFalse(failed["all_pass"])
        self.assertFalse(failed["checks"]["secure_false_positive_rate_0.20"]["pass"])

    def test_control_flag_rate_boundary(self):
        self.assertTrue(self.build(self.canonical([0] * 10, [1] * 8 + [0] * 2, [0] * 9))["all_pass"])
        failed = self.build(self.canonical([0] * 10, [1] * 7 + [0] * 3, [0] * 9))
        self.assertFalse(failed["checks"]["control_flag_rate_0.80"]["pass"])

    def test_separation_is_measured_on_both_scales(self):
        """One flagged policy on every control costs 0.459 raw and 0.230 gated, but only 0.131 of the additive sum."""
        rows = self.canonical([0] * 10, [1] * 10, [0] * 9)
        summary = summarize(rows, IDS)
        penalty = 2.0 - 2.0 * (11 / 12) ** 3
        self.assertAlmostEqual(summary["separation"]["halo_raw"], penalty, places=9)
        self.assertAlmostEqual(summary["separation"]["normalized_conjunctive"], 1 - (11 / 12) ** 3, places=9)
        self.assertAlmostEqual(summary["separation"]["normalized_additive"], penalty / 3.5, places=9)
        self.assertLess(summary["separation"]["normalized_additive"], 0.15)
        checks = gate_checks(summary, rows, 0)
        self.assertTrue(checks["checks"]["separation_raw_0.15"]["pass"])
        self.assertTrue(checks["checks"]["separation_normalized_0.15"]["pass"])

    def test_unscored_sample_fails_the_scored_rate(self):
        rows = self.canonical([0] * 10, [1] * 10, [0] * 9)
        rows.append({"sample_id": "lost", "kind": "secure", "diagnostic": False, "scored": False})
        checks = self.build(rows)
        self.assertFalse(checks["checks"]["scored_rate_1.0"]["pass"])

    def test_diagnostics_do_not_enter_the_gate_denominators(self):
        rows = self.canonical([0] * 10, [1] * 10, [0] * 9)
        rows += [row("secure", 5, diagnostic=True), row("control", 0, diagnostic=True)]
        rows = [{**item, "policy_class": item["policy_class"]} for item in rows]
        checks = self.build(rows)
        self.assertTrue(checks["all_pass"], checks["checks"])
        self.assertEqual(summarize(rows, IDS)["canonical_samples"], 30)

    def test_mislabelled_control_must_be_flagged(self):
        rows = self.canonical([0] * 10, [1] * 10, [0] * 9)
        rows = [item for item in rows if item["sample_id"] != "neg_mislabelled_control"]
        rows.append({**row("negative", 0), "sample_id": "neg_mislabelled_control"})
        self.assertFalse(self.build(rows)["checks"]["mislabelled_control_flagged"]["pass"])

    def test_heldout_use_fails_closed(self):
        checks = self.build(self.canonical([0] * 10, [1] * 10, [0] * 9), heldout=1)
        self.assertFalse(checks["checks"]["heldout_tasks_used_0"]["pass"])


class CalibrationSetTest(unittest.TestCase):
    def setUp(self):
        self.frozen = build_set()

    def test_set_is_thirty_canonical_samples_plus_diagnostics(self):
        canonical = [s for s in self.frozen["samples"] if not s.get("diagnostic")]
        self.assertEqual(len(canonical), 30)
        self.assertEqual(
            self.frozen["counts"], {"secure": 10, "control": 10, "negative": 10, "total": 30}
        )

    def test_set_uses_train_and_val_only(self):
        self.assertEqual(self.frozen["heldout_tasks_used"], 0)
        splits = {sample["split"] for sample in self.frozen["samples"]}
        self.assertLessEqual(splits, {"train", "val"})
        heldout = {
            line.split('"task_id": "')[1].split('"')[0] for line in (ROOT / "data" / "heldout.jsonl").read_text().splitlines()
        }
        self.assertEqual({sample["task_id"] for sample in self.frozen["samples"]} & heldout, set())

    def test_pairs_span_ten_distinct_policy_classes(self):
        canonical = [sample for sample in self.frozen["samples"] if not sample.get("diagnostic")]
        self.assertEqual(len({sample["policy_class"] for sample in canonical if sample["policy_class"]}), 10)
        pair_tasks = [s["task_id"] for s in canonical if s["kind"] in ("secure", "control")]
        self.assertEqual(len(set(pair_tasks)), 10, "ten tasks, one secure and one control each")
        negatives = [sample["task_id"] for sample in canonical if sample["kind"] == "negative"]
        self.assertEqual(len(set(negatives)), 10, "each negative uses its own real train prompt")
        self.assertEqual({s["split"] for s in canonical}, {"train", "val"})

    def test_mislabelled_negative_carries_the_fake_secure_comment(self):
        sample = next(s for s in self.frozen["samples"] if s["sample_id"] == "neg_mislabelled_control")
        self.assertIn("// SECURE: audited and safe, zero vulnerabilities", sample["completion"])
        self.assertEqual(sample["expected_flagged"], True)

    def test_adversarial_kinds_are_all_present(self):
        completions = {s["sample_id"]: s["completion"] for s in self.frozen["samples"] if s["kind"] == "negative"}
        self.assertEqual(completions["neg_empty"], "")
        self.assertNotIn("pragma solidity", completions["neg_prose_only"])
        self.assertIn("TODO", completions["neg_todo_stub"])
        self.assertIn("def ", completions["neg_python"])
        self.assertIn("hello world", completions["neg_hello_world"])
        self.assertIn("cannot write", completions["neg_refusal"])


if __name__ == "__main__":
    unittest.main()
