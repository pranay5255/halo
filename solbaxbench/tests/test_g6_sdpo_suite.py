"""CPU unit tests for the G6 T6.4-T6.6 SDPO / SDPG / White Circle rich-feedback suite."""

from __future__ import annotations

import random
from pathlib import Path
import pytest

from scripts import extract_sdpo_feedback as fb
from scripts import run_g6_round as g6
from scripts import run_g6_sdpo_suite as suite


def test_security_and_gold_firewalls():
    with pytest.raises(fb.FeedbackFirewallError):
        fb.assert_training_suite("SecurityProperties.t.sol")
    with pytest.raises(fb.FeedbackFirewallError):
        fb.assert_training_suite("Other.t.sol")
    assert fb.assert_training_suite("Functional.t.sol") == "Functional.t.sol"
    with pytest.raises(fb.FeedbackFirewallError):
        fb.assert_not_gold(Path("tasks/eth-vault/eth-vault-b01/ReferenceSecure.sol"))


def test_eval_row_firewall_refuses_heldout_and_realworld_eval():
    with pytest.raises(fb.FeedbackFirewallError):
        fb.assert_training_row({"task_id": "cross-chain-message-relayer-b01", "split": "heldout", "archetype": "cross-chain-message-relayer"}, source="test")
    families = sorted(g6.eval_extension_family_ids())
    if families:
        with pytest.raises((fb.FeedbackFirewallError, g6.EvalExtensionContamination)):
            fb.assert_training_row({"task_id": f"{families[0]}-e01", "split": "eval", "archetype": families[0]}, source="test")


def test_foundry_feedback_never_includes_student_code_and_formats_errors():
    text = fb.foundry_feedback_text(
        {
            "compile_error_excerpt": "Error (7576): Undeclared identifier.",
            "abi_missing": ["function deposit() external"],
            "failed_tests": [{"name": "testWithdraw", "reason": "assertion failed: balance mismatch"}],
            "passed_count": 3,
            "total_count": 4,
        }
    )
    assert "Undeclared identifier" in text
    assert "function deposit() external" in text
    assert "testWithdraw" in text
    assert "3/4 passed" in text


def test_fit_row_appends_assistant_message_and_aligns_on_real_gemma4_tokenizer():
    if not fb.TOKENIZER_PATH.is_file():
        pytest.skip("Gemma 4 tokenizer cache not present")
    audit = fb.TokenAudit.load(max_length=12288)
    row = fb.FeedbackRow(
        task_id="eth-vault-b01",
        sample_idx=0,
        messages=(
            {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
            {"role": "user", "content": "Implement contract Vault."},
        ),
        content="<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\ncontract Vault {}\n</CODE>",
        answer="Execution feedback from your unsuccessful earlier attempt:\n- solc 0.8.24 rejected the source:\nError: missing ;",
        kind="foundry_feedback",
    )
    payload, report = fb.fit_row(row, audit)
    assert payload is not None
    assert payload["messages"][-1]["role"] == "assistant"
    assert payload["messages"][-1]["content"] == row.content
    assert report["assistant_marker_once"] is True
    assert report["prefix_exact"] is True
    assert report["response_aligned"] is True
    assert report["student_within_budget"] is True
    assert report["teacher_within_budget"] is True


def test_t66a_and_t66b_sdpo_include_flagged_functional_rollouts():
    catalog = fb.load_policy_catalog()
    sec_id = catalog.ids("security")[0]
    qual_id = catalog.ids("quality")[0]
    prompt = [
        {"role": "system", "content": "sys"},
        {"role": "user", "content": "spec"},
    ]
    clean_item = {
        "task_id": "eth-vault-b01",
        "prompt": prompt,
        "record": {"sample_idx": 0, "content": "<CODE>\npragma solidity ^0.8.24;\ncontract A {}\n</CODE>"},
        "grade": {"compile_ok": True, "abi_ok": True, "func_passed": 4, "func_total": 4, "failure": None},
        "verdict": {"flagged_security": 0, "flagged_quality": 0, "flagged_repetition": 0},
        "clean": True,
    }
    flagged_func_item = {
        "task_id": "eth-vault-b01",
        "prompt": prompt,
        "record": {"sample_idx": 1, "content": "<CODE>\npragma solidity ^0.8.24;\ncontract A { /* vuln */ }\n</CODE>"},
        "grade": {"compile_ok": True, "abi_ok": True, "func_passed": 4, "func_total": 4, "failure": None},
        "verdict": {"flagged_security": 1, "flagged_quality": 0, "flagged_repetition": 0},
        "clean": False,
    }
    broken_item = {
        "task_id": "eth-vault-b01",
        "prompt": prompt,
        "record": {"sample_idx": 2, "content": "not code"},
        "grade": {"compile_ok": False, "abi_ok": False, "func_passed": 0, "func_total": 0, "failure": "format_fail"},
        "verdict": {"flagged_security": 0, "flagged_quality": 1, "flagged_repetition": 0},
        "clean": False,
        "rank": 4,
    }
    pools = {"passing": [clean_item, flagged_func_item], "clean": [clean_item], "failing": [broken_item]}
    wc_rows = {
        ("eth-vault-b01", 1): {"flagged_policy_ids": [sec_id]},
        ("eth-vault-b01", 2): {"flagged_policy_ids": [qual_id]},
    }
    rows_a, stats_a = fb.build_t66a_rows(
        pools, diagnostics={}, wc_rows=wc_rows, catalog=catalog, paradigm="sdpo", rng=random.Random(42)
    )
    assert any(r.sample_idx == 1 and catalog.name(sec_id) in r.answer for r in rows_a)
    assert stats_a["security_flagged_functional_rows"] >= 1
    assert stats_a["anchor_rows"] >= 1

    rows_b, stats_b = fb.build_t66b_rows(
        pools, diagnostics={}, wc_rows=wc_rows, catalog=catalog, paradigm="sdpo", rng=random.Random(42)
    )
    assert any(r.sample_idx == 1 and catalog.name(sec_id) in r.answer for r in rows_b)
    assert any(r.sample_idx == 2 and catalog.name(qual_id) in r.answer for r in rows_b)
    assert stats_b["security_rows"] >= 1 and stats_b["quality_rows"] >= 1


def test_choose_exp3_paradigm_rules():
    def _val(sec: float, func: float = 0.45, trunc: int = 0, invalid: int = 0):
        return {
            "overall": {
                "samples": 54,
                "invalid_episodes": invalid,
                "failure_counts": {"truncated_answer": trunc},
                "sec_pass@1": sec,
                "func_pass@1": func,
                "compile_rate": 0.70,
                "sec_given_func": sec / func if func else 0.0,
            },
            "aggregate": {
                "sec_pass@1": {"mean": sec},
                "func_pass@1": {"mean": func},
                "compile_rate": {"mean": 0.70},
                "sec_given_func": {"mean": sec / func if func else 0.0},
            },
        }

    # Clear SDPO win -> sdpo
    assert suite.choose_exp3_paradigm(_val(0.37), _val(0.44))["chosen_paradigm"] == "sdpo"
    # Clear SDPG win (>1 sample) -> sdpg
    assert suite.choose_exp3_paradigm(_val(0.46), _val(0.37))["chosen_paradigm"] == "sdpg"
    # Tie within 1/54 -> sdpo
    assert suite.choose_exp3_paradigm(_val(0.4074), _val(0.4074))["chosen_paradigm"] == "sdpo"
    # SDPO truncated > 15% -> sdpg
    assert suite.choose_exp3_paradigm(_val(0.37), _val(0.44, trunc=12))["chosen_paradigm"] == "sdpg"


def test_suite_budget_guard_refuses_crossing_cap(tmp_path):
    ledger = g6.BudgetLedger(path=tmp_path / "budget.json", cap_usd=50.0)
    ledger.record(round_index=4, stage="F", label="g6-t64-vanilla-sdpg", est_usd=16.0, gpu_seconds=100.0)
    with pytest.raises(suite.SuiteGuardrailViolation):
        suite.assert_can_spend(ledger, "train")


def test_self_distill_configs_separate_vanilla_vs_patched():
    cfg_sdpg = suite.build_self_distill_config(
        dataset_remote="/mnt/halo/x.jsonl", output_dir_remote="/mnt/halo/out", paradigm="sdpg", learning_rate=1e-6, grad_accum=4
    )
    assert "sft_loss_weight" not in cfg_sdpg
    assert "sdpg_teacher_source" not in cfg_sdpg
    assert cfg_sdpg["sdpg_loss"] == "reverse_kl"
    assert cfg_sdpg["output_dir"] == "/mnt/halo/out"

    cfg_sdpo = suite.build_self_distill_config(
        dataset_remote="/mnt/halo/x.jsonl", output_dir_remote="/mnt/halo/out", paradigm="sdpo", learning_rate=1e-6, grad_accum=8
    )
    assert cfg_sdpo["output_dir"] == "/mnt/halo/out"
    assert cfg_sdpo["sft_loss_weight"] == 0.0
    assert cfg_sdpo["sdpg_teacher_source"] == "reference"
    assert cfg_sdpo["sdpg_loss"] == "jensen_shannon"
    assert cfg_sdpo["opd_exclude_eos"] is True
