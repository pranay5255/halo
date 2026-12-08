from pathlib import Path
import json
import unittest

from scripts.build_shootout_slice import (
    HELDOUT_NAME,
    POLICY_QUOTA,
    TRAIN_COUNT,
    build_slice,
    load_rows,
    split_archetypes,
)


ROOT = Path(__file__).resolve().parents[1]
SPLIT = ROOT / "splits" / "archetype_split.json"
DATA = ROOT / "data"


class ShootoutSliceTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.split = json.loads(SPLIT.read_text(encoding="utf-8"))
        cls.manifest = build_slice()
        cls.rows = [
            json.loads(line)
            for line in (ROOT / "eval_results" / "shootout" / "shootout_tasks.jsonl")
            .read_text(encoding="utf-8")
            .splitlines()
            if line.strip()
        ]

    def test_slice_is_42_tasks_of_24_train_and_18_val(self):
        self.assertEqual(len(self.rows), 42)
        self.assertEqual(self.manifest["counts"]["train"], TRAIN_COUNT)
        self.assertEqual(sum(1 for row in self.rows if row["split"] == "train"), TRAIN_COUNT)
        self.assertEqual(sum(1 for row in self.rows if row["split"] == "val"), 18)
        self.assertEqual(sorted(row["index"] for row in self.rows), list(range(42)))
        self.assertEqual(len({row["task_id"] for row in self.rows}), 42)

    def test_slice_covers_every_train_and_val_archetype(self):
        train = {row["archetype"] for row in self.rows if row["split"] == "train"}
        val = {row["archetype"] for row in self.rows if row["split"] == "val"}
        self.assertEqual(train, set(split_archetypes(self.split, "train")))
        self.assertEqual(val, set(split_archetypes(self.split, "val")))

    def test_slice_covers_every_policy_class_at_quota(self):
        counts: dict[str, int] = {}
        for row in self.rows:
            if row["split"] == "train":
                counts[row["vuln_class"]] = counts.get(row["vuln_class"], 0) + 1
        self.assertEqual(set(counts), set(self.split["security_policy_names"]))
        self.assertTrue(all(count == POLICY_QUOTA for count in counts.values()), counts)

    def test_slice_shares_no_archetype_with_the_heldout_split(self):
        heldout = set(split_archetypes(self.split, HELDOUT_NAME))
        used = {row["archetype"] for row in self.rows}
        self.assertFalse(used & heldout)
        self.assertEqual(self.manifest["heldout_tasks_used"], 0)
        self.assertEqual(self.manifest["heldout_overlap_assertion"]["overlap"], [])

    def test_prompts_are_the_frozen_dataset_prompts(self):
        frozen = {
            row["task_id"]: row["prompt"]
            for split in ("train", "val")
            for row in load_rows(DATA, split)
        }
        for row in self.rows:
            self.assertEqual(row["prompt"], frozen[row["task_id"]])
            self.assertEqual(len(row["prompt"]), 2)
            self.assertEqual(row["prompt"][0]["role"], "system")


if __name__ == "__main__":
    unittest.main()
