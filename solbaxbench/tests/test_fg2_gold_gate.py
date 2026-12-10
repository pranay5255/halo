"""Unit tests for FG2 gold gate invariants and train JSONL prompt-only firewall."""

from __future__ import annotations

import pytest

from scripts import run_fg2_gold_gate as fg2


def test_validate_train_jsonl_rejects_leaked_fields():
    fg2.validate_train_jsonl_no_leakage([{"prompt": [{"role": "user", "content": "hi"}], "task_id": "t1", "archetype": "a1"}])
    with pytest.raises(ValueError):
        fg2.validate_train_jsonl_no_leakage(
            [{"prompt": [], "task_id": "t1", "archetype": "a1", "vuln_classes": ["Reentrancy"]}]
        )
    with pytest.raises(ValueError):
        fg2.validate_train_jsonl_no_leakage(
            [{"prompt": [], "task_id": "t1", "archetype": "a1", "reference_secure": "contract X {}"}]
        )
