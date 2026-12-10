"""Unit tests for Final Cycle FG1 unified 61-family split and zero-leakage invariants."""

from __future__ import annotations

from scripts import build_final_split as bfs


def test_final_split_totals_disjointness_and_coverage():
    split = bfs.build_split()
    assert split["total_tasks"] == 275
    assert split["total_families"] == 61
    assert split["counts"]["train"]["families"] == 33
    assert split["counts"]["train"]["tasks"] == 184
    assert split["counts"]["val"]["families"] == 10
    assert split["counts"]["val"]["tasks"] == 43
    assert split["counts"]["heldout"]["families"] == 18
    assert split["counts"]["heldout"]["tasks"] == 48
    assert all(split["invariants"].values())

    # Double-check zero overlap in family IDs, task IDs, and contract names
    fams = {s: {f["family_id"] for f in split["families"] if f["split"] == s} for s in ("train", "val", "heldout")}
    tids = {s: {t["task_id"] for t in split["tasks"][s]} for s in ("train", "val", "heldout")}
    names = {s: {t["contract_name"] for t in split["tasks"][s]} for s in ("train", "val", "heldout")}
    for a, b in (("train", "val"), ("train", "heldout"), ("val", "heldout")):
        assert not (fams[a] & fams[b])
        assert not (tids[a] & tids[b])
        assert not (names[a] & names[b])

    # Every heldout family must come exclusively from untouched extensions/realworld/
    assert all(t["source_corpus"] == "realworld_eval" for t in split["tasks"]["heldout"])
    assert set(split["vuln_class_distribution"]["train"]) == bfs.ALL_12_VULN_CLASSES
    assert set(split["vuln_class_distribution"]["heldout"]) == bfs.ALL_12_VULN_CLASSES
    assert len(split["vuln_class_distribution"]["val"]) >= 11
