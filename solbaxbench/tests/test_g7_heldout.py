"""Unit tests for Gate G7 held-out runner and judge_eval_solbaxbench wrapper."""

from __future__ import annotations

import pytest

from scripts import judge_eval_solbaxbench as judge
from scripts import run_g7_heldout as g7


def test_judge_wrapper_enforces_report_to_none():
    rem, rt = judge.build_eval_argv(["--dataset", "data/heldout.jsonl", "--report_to=none"])
    assert rt == "none"
    assert rem == ["--dataset", "data/heldout.jsonl"]
    with pytest.raises(SystemExit):
        judge.build_eval_argv(["--dataset", "data/heldout.jsonl", "--report_to=wandb"])


def test_load_all_g6_arms_puts_pre_locked_winner_first():
    arms = g7.load_all_g6_arms()
    assert len(arms) == 12
    assert arms[0]["arm_id"] == g7.PRE_LOCKED_ARM_ID
    assert all(a["arm_id"] != "base" for a in arms)


def test_heldout_jobs_geometry():
    jobs = g7.heldout_jobs(["t1", "t2"])
    assert len(jobs) == 6
    assert {j["seed"] for j in jobs} == {0, 1, 2}
