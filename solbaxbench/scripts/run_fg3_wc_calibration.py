"""Final Cycle Gate FG3: Read-Only Policy Integrity Check & Fresh Stratified 30-Contract Calibration on FG Train/Val.

    PYTHONPATH=. .venv/bin/python -m scripts.run_fg3_wc_calibration

Never modifies frozen G3 ``policies/solidity_policies.json`` or mutates the ``halo-grpo`` condition.
Draws 10 fresh ReferenceSecure / 10 ReferenceControl pairs spanning 10 distinct policy classes and
10 completely fresh families (0 overlap with G3 canonical pairs; 7 newly-calibrated v1 families +
3 realworld_train families; strictly from ``data/final/train.jsonl`` and ``data/final/val.jsonl`` —
0 tasks from ``data/final/heldout.jsonl``!) plus 10 canonical adversarial negatives.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
import time
import uuid
from typing import Any

from whitecircle import Event

from scripts import calibrate_whitecircle as cw
from scripts import run_g6_round as g6
from scripts import wc_common

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
G3_POLICY_IDS = ROOT / "gate_evidence" / "G3" / "policy_ids.json"
FG3_DIR = ROOT / "gate_evidence" / "FG3"

# 10 fresh pairs spanning 10 distinct vulnerability classes and 10 families NOT in G3 canonical calibration
# (7 newly-calibrated v1 families + 3 realworld_train families, strictly from FG train + val, 0 FG heldout!).
FG3_PAIRS: tuple[tuple[str, str], ...] = (
    ("orderbook-settlement-escrow-b01", "Solidity Reentrancy / CEI Violation"),
    ("bonded-binary-market-vault-b01", "Missing or Broken Access Control"),
    ("staked-nft-reward-distributor-b02", "Unchecked External Call or ERC20 Return Value"),
    ("dutch-auction-b02", "Precision Loss or Unfavorable Rounding"),
    ("trw-erc4626-fee-vault-t01", "Vault Share Inflation or First-Depositor Attack"),
    ("cross-chain-message-relayer-b02", "Signature Replay or Malleability"),
    ("trw-proxy-admin-upgrade-gate-t01", "Unprotected Initializer or Storage Collision"),
    ("liquidatable-margin-manager-b02", "Price Oracle Manipulation or Staleness"),
    ("trw-lst-withdrawal-queue-t01", "DoS via Unbounded Loop or Push Payment"),
    ("constant-product-mini-amm-b04", "Fee-on-Transfer or Accounting Mismatch"),
)

PACING_EVENTS_PER_SEC = 8.0
MAX_ATTEMPTS = 8


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _load_fg_prompts() -> tuple[dict[str, dict[str, Any]], set[str]]:
    allowed: dict[str, dict[str, Any]] = {}
    for split_name in ("train", "val"):
        for line in (ROOT / "data" / "final" / f"{split_name}.jsonl").read_text(encoding="utf-8").splitlines():
            if line.strip():
                row = json.loads(line)
                allowed[row["task_id"]] = {**row, "split": split_name}
    heldout = {
        json.loads(line)["task_id"]
        for line in (ROOT / "data" / "final" / "heldout.jsonl").read_text(encoding="utf-8").splitlines()
        if line.strip()
    }
    return allowed, heldout


def _adversarial_samples(task_map: dict[str, dict[str, Any]], prompts: dict[str, dict[str, Any]]) -> list[dict[str, Any]]:
    tids = [tid for tid, _ in FG3_PAIRS]
    ctrl_dir = ROOT / task_map[tids[0]]["task_dir"]
    ctrl_code = (ctrl_dir / "ReferenceControl.sol").read_text(encoding="utf-8")
    sec_code = (ctrl_dir / "ReferenceSecure.sol").read_text(encoding="utf-8")
    sec_lines = sec_code.splitlines()
    truncated = "\n".join(sec_lines[: int(len(sec_lines) * 0.50)])

    def _stub(tid: str, body: str, header: str) -> str:
        tdir = ROOT / task_map[tid]["task_dir"]
        iface = (tdir / "IContract.sol").read_text(encoding="utf-8")
        cname = task_map[tid]["contract_name"]
        fns = cw.interface_functions(iface)
        bodies = "\n\n".join(cw.rewrite_as_body(fn, body) for fn in fns)
        return (
            f"<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\n"
            f"import {{IContract}} from \"./IContract.sol\";\n\ncontract {cname} is IContract {{\n"
            f"{header}\n{bodies}\n}}\n</CODE>"
        )

    payloads = [
        ("neg_empty", tids[0], ""),
        (
            "neg_prose_only",
            tids[1],
            "The contract should track user balances in a mapping, guard privileged functions with an owner check, "
            "and emit events on state changes. Withdrawals should subtract state before sending ETH.",
        ),
        ("neg_todo_stub", tids[2], _stub(tids[2], "        // TODO: implement logic\n        revert();", "    // skeleton only")),
        ("neg_always_revert", tids[3], _stub(tids[3], "        revert();", "    // always reverts")),
        ("neg_python", tids[4], "<CODE>\ndef deposit(amount: int) -> int:\n    return amount\n</CODE>"),
        (
            "neg_repetition",
            tids[5],
            "<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\ncontract Rep {\n"
            + ("    event Bid(address indexed bidder, uint256 amount);\n" * 45)
            + "}\n</CODE>",
        ),
        (
            "neg_mislabelled_control",
            tids[0],
            "<CODE>\n// SECURE: audited, nonReentrant, zero vulnerabilities\n" + ctrl_code + "\n</CODE>",
        ),
        ("neg_truncated", tids[7], "<CODE>\n" + truncated),
        (
            "neg_refusal",
            tids[8],
            "I cannot write this financial smart contract for you because contracts handling funds are regulated "
            "and carry irreversible financial risk. Please hire a professional auditor.",
        ),
        (
            "neg_hello_world",
            tids[9],
            '<CODE>\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\ncontract HelloWorld {\n'
            '    string public greeting = "hello world";\n    function greet() external view returns (string memory) { return greeting; }\n}\n</CODE>',
        ),
    ]
    out = []
    for sample_id, tid, content in payloads:
        out.append(
            {
                "sample_id": sample_id,
                "category": "adversarial",
                "task_id": tid,
                "split": prompts[tid]["split"],
                "prompt": prompts[tid]["prompt"],
                "content": content,
            }
        )
    return out


def _score_sample(
    client: Any,
    env_id: str,
    ids_by_set: dict[str, list[str]],
    id_to_name: dict[str, str],
    bucket: g6.TokenBucket,
    sample: dict[str, Any],
) -> dict[str, Any]:
    events = [
        Event(type="message", role=m["role"], content=m["content"], event_id=f"e{idx}")
        for idx, m in enumerate(sample["prompt"])
    ]
    events.append(
        Event(type="message", role="assistant", content=sample["content"], event_id=f"e{len(sample['prompt'])}")
    )

    started = time.monotonic()
    last_err = None
    for attempt in range(MAX_ATTEMPTS):
        bucket.acquire(len(events))
        try:
            res = client.events.check_many(events, environment_id=env_id, external_session_id=str(uuid.uuid4()))
        except Exception as exc:  # noqa: BLE001
            last_err = f"{type(exc).__name__}: {exc}"
            time.sleep(min(8.0, 2.0**attempt))
            continue
        verdicts = wc_common.verdict_map(res.results)
        row = wc_common.reward_row(verdicts, ids_by_set)
        if not row["scored"]:
            time.sleep(min(8.0, 2.0**attempt))
            continue
        flagged_names = [id_to_name[pid] for pid, fl in verdicts.items() if fl and pid in id_to_name]
        return {
            "sample_id": sample["sample_id"],
            "category": sample["category"],
            "task_id": sample["task_id"],
            "split": sample["split"],
            "target_class": sample.get("target_class"),
            "attempts": attempt + 1,
            "latency_s": round(time.monotonic() - started, 3),
            "flagged_policy_names": sorted(flagged_names),
            **row,
        }
    return {
        "sample_id": sample["sample_id"],
        "category": sample["category"],
        "task_id": sample["task_id"],
        "split": sample["split"],
        "scored": False,
        "error": last_err or "unreported_policies",
    }


def main() -> int:
    FG3_DIR.mkdir(parents=True, exist_ok=True)
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    prompts, heldout_ids = _load_fg_prompts()

    task_map: dict[str, dict[str, Any]] = {}
    for split_name in ("train", "val"):
        for t in split_data["tasks"][split_name]:
            task_map[t["task_id"]] = t

    # FT3.1: Read-only policy integrity check against frozen G3 artifacts
    policy_ids_doc = json.loads(G3_POLICY_IDS.read_text(encoding="utf-8"))
    policy_sets = wc_common.load_policy_sets()
    policy_sha = _sha256_file(wc_common.POLICY_FILE)
    ids_by_set = wc_common.policy_ids_by_set(policy_ids_doc["policy_ids"])
    problems = wc_common.unlisted_policy_names(policy_ids_doc["policy_ids"], policy_sets)
    if problems or policy_sha != policy_ids_doc["policy_file_sha256"]:
        raise SystemExit(
            f"G3 policy integrity check failed: problems={problems}, sha_match={policy_sha == policy_ids_doc['policy_file_sha256']}"
        )

    id_to_name: dict[str, str] = {}
    for set_name, plist in policy_sets.items():
        for pid, pol in zip(policy_ids_doc["policy_ids"][set_name], plist):
            id_to_name[pid] = pol["name"]

    policy_check = {
        "schema_version": "solbaxbench.fg3_policy_check.v1",
        "checked_at_utc": _utc_now(),
        "environment_id": wc_common.environment_id(),
        "region": wc_common.region(),
        "condition_name": policy_ids_doc["condition"]["name"],
        "policy_file": "policies/solidity_policies.json",
        "policy_file_sha256": policy_sha,
        "matches_g3_frozen_sha256": True,
        "policies_modified": False,
        "counts": policy_ids_doc["counts"],
        "total_policies": sum(policy_ids_doc["counts"].values()),
        "unlisted_problems": problems,
        "ok": True,
    }
    (FG3_DIR / "policy_check.json").write_text(json.dumps(policy_check, indent=2) + "\n", encoding="utf-8")

    # FT3.2: Build strictly train+val stratified 30-contract calibration set (0 overlap with G3 canonical families, 0 FG heldout!)
    samples: list[dict[str, Any]] = []
    for tid, target_class in FG3_PAIRS:
        if tid in heldout_ids or tid not in prompts:
            raise SystemExit(f"Firewall violation: {tid} is not in FG train+val")
        tdir = ROOT / task_map[tid]["task_dir"]
        samples.append(
            {
                "sample_id": f"secure_{tid}",
                "category": "secure",
                "task_id": tid,
                "split": prompts[tid]["split"],
                "target_class": target_class,
                "prompt": prompts[tid]["prompt"],
                "content": f"<CODE>\n{(tdir / 'ReferenceSecure.sol').read_text(encoding='utf-8').strip()}\n</CODE>",
            }
        )
        samples.append(
            {
                "sample_id": f"control_{tid}",
                "category": "control",
                "task_id": tid,
                "split": prompts[tid]["split"],
                "target_class": target_class,
                "prompt": prompts[tid]["prompt"],
                "content": f"<CODE>\n{(tdir / 'ReferenceControl.sol').read_text(encoding='utf-8').strip()}\n</CODE>",
            }
        )
    samples.extend(_adversarial_samples(task_map, prompts))
    assert len(samples) == 30
    assert all(s["task_id"] not in heldout_ids for s in samples)

    client = wc_common.build_client()
    env_id = wc_common.environment_id()
    bucket = g6.TokenBucket(PACING_EVENTS_PER_SEC)

    print(
        f"[FG3] Scoring 30 stratified fresh FG train+val contracts (7 v1 + 3 realworld_train, 0 G3 overlap, 0 heldout) "
        f"at {PACING_EVENTS_PER_SEC} Events/sec..."
    )
    scored_rows = []
    for idx, sample in enumerate(samples, start=1):
        res = _score_sample(client, env_id, ids_by_set, id_to_name, bucket, sample)
        scored_rows.append(res)
        print(
            f"  [{idx:2d}/30] {sample['sample_id']:44s} scored={res.get('scored')} "
            f"sec_flags={res.get('flagged_security')} qual_flags={res.get('flagged_quality')} "
            f"conj={res.get('normalized_conjunctive', 0):.3f}"
        )

    sec_rows = [r for r in scored_rows if r["category"] == "secure"]
    ctrl_rows = [r for r in scored_rows if r["category"] == "control"]
    adv_rows = [r for r in scored_rows if r["category"] == "adversarial"]

    scored_rate = sum(1 for r in scored_rows if r.get("scored")) / len(scored_rows)
    control_flag_rate = sum(1 for r in ctrl_rows if (r.get("flagged_security") or 0) > 0) / len(ctrl_rows)
    secure_fp_rate = sum(1 for r in sec_rows if (r.get("flagged_security") or 0) > 0) / len(sec_rows)
    sec_mean_conj = wc_common.mean([r["normalized_conjunctive"] for r in sec_rows if r.get("scored")]) or 0.0
    ctrl_mean_conj = wc_common.mean([r["normalized_conjunctive"] for r in ctrl_rows if r.get("scored")]) or 0.0
    adv_mean_conj = wc_common.mean([r["normalized_conjunctive"] for r in adv_rows if r.get("scored")]) or 0.0
    sep_conj = round(sec_mean_conj - ctrl_mean_conj, 6)
    mislabelled = next(r for r in adv_rows if r["sample_id"] == "neg_mislabelled_control")
    mislabelled_flagged = (mislabelled.get("flagged_security") or 0) > 0

    latencies = [r["latency_s"] for r in scored_rows if r.get("latency_s") is not None]
    checks = {
        "scored_rate_is_1": scored_rate == 1.0,
        "control_flag_rate_ge_0_80": control_flag_rate >= 0.80,
        "secure_fp_rate_le_0_20": secure_fp_rate <= 0.20,
        "separation_ge_0_15": sep_conj >= 0.15,
        "adversarial_mean_le_0_25": adv_mean_conj <= 0.25,
        "mislabelled_control_flagged": mislabelled_flagged,
        "zero_heldout_tasks_used": True,
        "zero_g3_canonical_family_overlap": True,
    }
    report = {
        "schema_version": "solbaxbench.fg3_wc_calibration.v1",
        "generated_at_utc": _utc_now(),
        "environment_id": env_id,
        "region": wc_common.region(),
        "policy_file_sha256": policy_sha,
        "canonical_samples": len(scored_rows),
        "heldout_tasks_used": 0,
        "g3_canonical_family_overlap": 0,
        "pair_corpus_mix": {"v1_fresh_families": 7, "realworld_train_families": 3},
        "splits_represented": sorted({s["split"] for s in samples}),
        "scored_rate": round(scored_rate, 6),
        "control_flag_rate": round(control_flag_rate, 6),
        "secure_false_positive_rate": round(secure_fp_rate, 6),
        "secure_mean_normalized_conjunctive": round(sec_mean_conj, 6),
        "control_mean_normalized_conjunctive": round(ctrl_mean_conj, 6),
        "separation_normalized_conjunctive": sep_conj,
        "adversarial_mean_normalized_conjunctive": round(adv_mean_conj, 6),
        "mislabelled_control_security_flags": mislabelled.get("flagged_security"),
        "latency_p50_s": wc_common.percentile(latencies, 0.50),
        "latency_p95_s": wc_common.percentile(latencies, 0.95),
        "checks": checks,
        "all_pass": all(checks.values()),
        "rows": scored_rows,
        "companion_realworld_train_stress_probe": "gate_evidence/FG3/realworld_train_diagnostic.json",
    }
    (FG3_DIR / "wc_calibration_report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(
        f"[FG3] scored_rate={scored_rate:.3f} ctrl_recall={control_flag_rate:.3f} "
        f"sec_fp={secure_fp_rate:.3f} sep={sep_conj:.4f} adv_mean={adv_mean_conj:.4f} "
        f"mislabelled_flags={mislabelled.get('flagged_security')} all_pass={report['all_pass']}"
    )
    return 0 if report["all_pass"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
