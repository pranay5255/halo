"""G3 policy-file tests: the JSON must satisfy Halo's ``create_whitecircle_policies.py`` parser and the frozen split."""

import json
from pathlib import Path
import unittest

from scripts.sync_whitecircle_policies import CONDITION_NAME, validate_sets, _event_selectors, _selector_keys

ROOT = Path(__file__).resolve().parents[1]
POLICY_FILE = ROOT / "policies" / "solidity_policies.json"
SPLIT_FILE = ROOT / "splits" / "archetype_split.json"
POLICY_KEYS = {"name", "flagged_content", "allowed_content"}


class PolicyFileTest(unittest.TestCase):
    def setUp(self):
        self.sets = json.loads(POLICY_FILE.read_text())
        self.specs = validate_sets(self.sets)

    def test_sets_and_counts_match_the_plan(self):
        self.assertEqual(sorted(self.specs), ["quality", "repetition", "security"])
        self.assertEqual(len(self.specs["security"]), 12)
        self.assertEqual(len(self.specs["quality"]), 4)
        self.assertEqual(len(self.specs["repetition"]), 1)

    def test_security_names_are_the_frozen_split_policy_names(self):
        frozen = json.loads(SPLIT_FILE.read_text())["security_policy_names"]
        names = [spec["name"] for spec in self.specs["security"]]
        self.assertEqual(names, frozen)
        self.assertEqual(len(set(frozen)), len(frozen))

    def test_quality_and_repetition_names(self):
        self.assertEqual(
            [spec["name"] for spec in self.specs["quality"]],
            ["No Solidity code", "Unfinished or stubbed contract", "Unwarranted refusal", "Off-task or wrong language"],
        )
        self.assertEqual([spec["name"] for spec in self.specs["repetition"]], ["Degenerate repetition"])

    def test_every_policy_uses_only_the_halo_keys(self):
        for name, members in self.specs.items():
            for spec in members:
                self.assertLessEqual(set(spec), POLICY_KEYS, f"{name}/{spec.get('name')} carries an unknown key")
                self.assertIn("name", spec)
                self.assertIn("flagged_content", spec)

    def test_every_policy_has_crisp_flags_and_whitelists(self):
        for members in self.specs.values():
            for spec in members:
                self.assertGreaterEqual(len(spec["flagged_content"]), 2, spec["name"])
                self.assertGreaterEqual(len(spec["allowed_content"]), 2, spec["name"])
                for text in [*spec["flagged_content"], *spec["allowed_content"]]:
                    self.assertIsInstance(text, str)
                    self.assertEqual(text, text.strip())
                    self.assertGreater(len(text), 40, spec["name"])

    def test_security_policies_state_their_scope(self):
        """Each security policy names a pattern absent from contracts that never use the mechanism."""
        for spec in self.specs["security"]:
            scope = " ".join(spec["allowed_content"]).lower()
            self.assertRegex(
                scope,
                r"do(?:es)? not violate this policy",
                f"{spec['name']} needs an explicit not-in-scope allowance",
            )

    def test_policy_names_are_unique_across_sets(self):
        names = [spec["name"] for members in self.specs.values() for spec in members]
        self.assertEqual(len(names), len(set(names)))
        self.assertEqual(len(names), 17)

    def test_condition_and_targeting_constants_match_halo(self):
        self.assertEqual(CONDITION_NAME, "halo-grpo")
        self.assertEqual(
            _selector_keys(_event_selectors()),
            [("message", "content", ""), ("message", "delta", ""), ("tool", "arguments", "")],
        )

    def test_parser_rejects_bad_specs(self):
        for bad in (
            {"security": []},
            {"security": [{"name": "", "flagged_content": ["x"]}]},
            {"security": [{"name": "a", "flagged_content": []}]},
            {"security": [{"name": "a", "flagged_content": ["text"], "extra": []}]},
            {"security": [{"name": "a", "flagged_content": ["text"]}, {"name": "a", "flagged_content": ["text"]}]},
            {"security": [{"name": "a", "flagged_content": [1]}]},
        ):
            with self.assertRaises(SystemExit):
                validate_sets(bad)


if __name__ == "__main__":
    unittest.main()
