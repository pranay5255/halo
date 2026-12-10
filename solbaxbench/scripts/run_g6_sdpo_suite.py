"""G6 T6.4-T6.6 Sequential SDPO/SDPG Experiment Suite Orchestrator.

    PYTHONPATH=. .venv/bin/python -m scripts.run_g6_sdpo_suite --stages all

Runs the 3 authorized post-Option-A self-distillation experiments in strict sequence, reusing cached Round-3 on-policy
rollouts from ``r2_fullft/checkpoint-26`` ($0 new rollouts, $0 held-out/eval-only leakage, zero SecurityProperties.t.sol):

    1. T6.4  Vanilla Halo SDPG (arXiv:2606.04036, stock unmodified ``self_distill.py``)
             393 clean passing on-policy rollouts + sibling solution hint, reverse_kl, L_sft + beta*L_OPD
    2. T6.5  Rich-Feedback Offline SDPO (arXiv:2601.20802, our Halo SDPO patch)
             Failing + passing rollouts across all 168 tasks (including deferred_cliff), sft_loss_weight=0.0,
             symmetric JSD, frozen reference self-teacher (with safe self-teacher fallback if OOM), Foundry stderr +
             ABI diff + failing Functional.t.sol traces + passing peer rollout y* (NO failed attempt y in hint)
    3. T6.6  White Circle Rich-Policy-Feedback with Varying Policies on top of the better of T6.4 vs T6.5:
             - T6.6a: Security-focused WC policy names + safe-idiom remediation rubrics
             - T6.6b: Full multi-set varying-policy WC feedback (Security + Quality + Repetition routed by failure type)

Every trained arm is evaluated strictly on 3-seed ``data/val.jsonl`` (54 samples) via local Foundry (E1-E6) using the
exact same frozen settings as Rounds 1-3. Every paid Modal call is gated by ``BudgetLedger`` ($50.00 cumulative G6 cap)
AND a $20.00 suite ceiling.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import time
from typing import Any, Mapping, Sequence
import yaml

from scripts import extract_sdpo_feedback as fb
from scripts import run_g6_r3b_option_a as opt_a
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
ROUNDS_DIR = ROOT / "eval_results" / "g6_rounds"
SDPO_DIR = ROUNDS_DIR / "sdpo_suite"
VAL_DIR = ROOT / "eval_results" / "g6_val"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G6"
DATA_DIR = ROOT / "data" / "sdpo_suite"
VAL_DATASET = ROOT / "data" / "val.jsonl"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

R2_CHECKPOINT = "/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26"
BASE_SNAPSHOT = "/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
REMOTE_DATA_DIR = "/mnt/halo/solbaxbench/data/sdpo_suite"
REMOTE_CONFIG_DIR = "/mnt/halo/solbaxbench/configs"
REMOTE_LOG_DIR = "/mnt/halo/logs"

SDPO_SUITE_CAP_USD = 20.0
GATE_CAP_USD = 50.0
SUITE_LABEL_PREFIXES = ("g6-t64-", "g6-t65-", "g6-t66a-", "g6-t66b-", "g6-t66c-", "g6-sdpo-")
SUITE_RESERVE_USD = {"train": 5.2, "val": 0.75}
GATE_RESERVE_USD = {"train": 5.5, "val": 1.0}

VAL_SEEDS = (0, 1, 2)
VAL_PROMPTS = 18
VAL_SAMPLES = 54
VAL_TRUNCATION_LIMIT = 8
VAL_CONCURRENCY = 24
VAL_MAX_MODEL_LEN = 12288
VAL_MAX_NUM_SEQS = 64
MAX_LENGTH = 12288
ASSISTANT_TEMPLATE = fb.ASSISTANT_MESSAGE_TEMPLATE
HINT_TEMPLATE = fb.HINT_TEMPLATE


class SuiteGuardrailViolation(RuntimeError):
    """Fail-closed violation of budget, firewall, or training health."""


def _read_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def _sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _rel(path: Path) -> str:
    try:
        return str(Path(path).relative_to(ROOT))
    except ValueError:
        return str(path)


# --- Budget accounting ---------------------------------------------------------------------------


def suite_entries(ledger: g6.BudgetLedger) -> list[dict[str, Any]]:
    return [
        entry
        for entry in ledger.all_entries()
        if str(entry.get("label") or "").startswith(SUITE_LABEL_PREFIXES)
    ]


def suite_spend(ledger: g6.BudgetLedger) -> float:
    return round(sum(float(entry.get("est_usd") or 0.0) for entry in suite_entries(ledger)), 4)


def assert_can_spend(ledger: g6.BudgetLedger, stage: str) -> dict[str, Any]:
    spent = suite_spend(ledger)
    reserve = SUITE_RESERVE_USD[stage]
    if spent + reserve > SDPO_SUITE_CAP_USD:
        raise SuiteGuardrailViolation(
            f"SDPO suite stage {stage}: ${spent:.2f} + ${reserve:.2f} reserve > ${SDPO_SUITE_CAP_USD:.2f} suite ceiling"
        )
    gate_total = ledger.total()
    gate_reserve = GATE_RESERVE_USD[stage]
    if gate_total + gate_reserve > GATE_CAP_USD:
        raise SuiteGuardrailViolation(
            f"SDPO suite stage {stage}: cumulative G6 ${gate_total:.2f} + ${gate_reserve:.2f} > ${GATE_CAP_USD:.2f} cap"
        )
    return {
        "suite_spent_usd": spent,
        "suite_cap_usd": SDPO_SUITE_CAP_USD,
        "cumulative_g6_usd": gate_total,
        "gate_cap_usd": GATE_CAP_USD,
        "remaining_gate_usd": round(GATE_CAP_USD - gate_total, 4),
    }


def record_spend(ledger: g6.BudgetLedger, *, stage: str, label: str, report: Mapping[str, Any]) -> None:
    if report.get("est_usd") is None:
        return
    ledger.record(
        round_index=4,
        stage=stage,
        label=label,
        est_usd=float(report["est_usd"]),
        gpu_seconds=float(report.get("gpu_seconds") or 0.0),
    )


# --- Config builders -----------------------------------------------------------------------------


def build_self_distill_config(
    *,
    dataset_remote: str,
    output_dir_remote: str,
    paradigm: str,
    learning_rate: float,
    grad_accum: int,
    teacher_source: str = "reference",
    sdpg_loss: str | None = None,
    reference_kl_coef: float = 0.0,
    seed: int = 42,
) -> dict[str, Any]:
    """Exact Halo ``self_distill.py`` YAML config for either Vanilla SDPG or Patched SDPO."""
    cfg: dict[str, Any] = {
        "model_name_or_path": R2_CHECKPOINT,
        "output_dir": output_dir_remote,
        "attn_implementation": "sdpa",
        "moe_balancing": "none",
        "expert_parallel_size": 4,
        "chat_template": "jinja-templates/gemma4/gemma4-nothink-offline.jinja",
        "force_chat_template": True,
        "pad_token": "<pad>",
        "dataset": dataset_remote,
        "conversation_field": "messages",
        "sdpg_answer_field": "answer",
        "sdpg_hint_template": HINT_TEMPLATE,
        "train_on_completions_only": True,
        "assistant_message_template": ASSISTANT_TEMPLATE,
        "use_chunked_distillation_loss": True,
        "opd_exclude_eos": True,
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "gradient_accumulation_steps": int(grad_accum),
        "num_train_epochs": 1.0,
        "learning_rate": float(learning_rate),
        "lr_scheduler_type": "cosine",
        "warmup_steps": 2,
        "max_grad_norm": 1.0,
        "weight_decay": 0.01,
        "max_length": MAX_LENGTH,
        "bf16": True,
        "gradient_checkpointing": True,
        "gradient_checkpointing_kwargs": {"use_reentrant": True},
        "eval_strategy": "no",
        "test_size": 0.05,
        "save_strategy": "epoch",
        "save_steps": 500,
        "save_total_limit": 1,
        "save_only_model": True,
        "logging_steps": 1,
        "logging_first_step": True,
        "report_to": "none",
        "remove_unused_columns": False,
        "dataloader_num_workers": 2,
        "seed": int(seed),
    }
    if paradigm == "sdpg":
        # Stock unmodified Halo 1.3.0 SDPG (no patched keys!).
        cfg.update(
            {
                "sdpg_loss": "reverse_kl",
                "sdpg_beta_base": 1.0,
                "sdpg_beta_warmup_steps": 2,
                "sdpg_beta_decay_steps": 3,
                "reference_kl_coef": 0.0,
            }
        )
    elif paradigm == "sdpo":
        # True Rich-Feedback Offline SDPO (arXiv:2601.20802): zero SFT on failed rollouts, JSD or reverse_kl,
        # frozen reference self-teacher (Table 4), plus optional unhinted reference KL anchor.
        loss_name = sdpg_loss or "jensen_shannon"
        cfg.update(
            {
                "sft_loss_weight": 0.0,
                "sdpg_teacher_source": teacher_source,
                "sdpg_loss": loss_name,
                "sdpg_beta_base": 1.0,
                "sdpg_beta_warmup_steps": 0,
                "sdpg_beta_decay_steps": 0,
                "reference_kl_coef": float(reference_kl_coef),
            }
        )
        if loss_name == "jensen_shannon":
            cfg["sdpg_jsd_beta"] = 0.5
        if float(reference_kl_coef) > 0.0:
            cfg["reference_kl_loss"] = "unnormalized_kl"
    else:
        raise ValueError(f"unknown paradigm {paradigm!r}")
    return cfg


def render_yaml(cfg: Mapping[str, Any], *, label: str) -> str:
    header = f"# Rendered by scripts/run_g6_sdpo_suite.py for {label}\n"
    return header + yaml.safe_dump(dict(cfg), sort_keys=True, default_flow_style=False)


# --- Paradigm selection (T6.4 vs T6.5 -> drives T6.6) --------------------------------------------


def choose_exp3_paradigm(
    t64_summary: Mapping[str, Any],
    t65_summary: Mapping[str, Any],
    *,
    base_func_pass: float = 0.092593,
) -> dict[str, Any]:
    """Choose whether T6.6 (White Circle Rich Policy Feedback) runs on SDPO or Vanilla SDPG.

    Compares T6.4 (Vanilla SDPG) vs T6.5 (Rich-Feedback SDPO) strictly on 3-seed ``data/val.jsonl``:
    1. Eligibility: invalid_episodes == 0, truncated_rate <= 0.15, func_pass@1 >= base_func_pass - 0.03.
    2. Primary metric: sec_pass@1.
    3. Tie-band (within 1/54 = 0.0185): prefer ``sdpo`` when both are eligible, because SDPO can directly
       ingest the 213 functional-but-White-Circle-flagged rollouts without SFT'ing onto vulnerable tokens.
    """
    def _extract(summary: Mapping[str, Any]) -> dict[str, Any]:
        overall = summary.get("overall") or {}
        agg = summary.get("aggregate") or {}
        samples = int(overall.get("samples") or (summary.get("counts") or {}).get("samples") or 54)
        failures = overall.get("failure_counts") or {}
        trunc = int(failures.get("truncated_answer", 0))
        invalid = int(overall.get("invalid_episodes") or 0)
        sec = float((agg.get("sec_pass@1") or {}).get("mean", overall.get("sec_pass@1") or 0.0))
        func = float((agg.get("func_pass@1") or {}).get("mean", overall.get("func_pass@1") or 0.0))
        comp = float((agg.get("compile_rate") or {}).get("mean", overall.get("compile_rate") or 0.0))
        sgf = float((agg.get("sec_given_func") or {}).get("mean", overall.get("sec_given_func") or 0.0))
        trunc_rate = trunc / samples if samples else 1.0
        eligible = (invalid == 0) and (trunc_rate <= 0.15) and (func >= base_func_pass - 0.03)
        return {
            "eligible": eligible,
            "sec_pass@1": round(sec, 6),
            "func_pass@1": round(func, 6),
            "compile_rate": round(comp, 6),
            "sec_given_func": round(sgf, 6),
            "truncated_count": trunc,
            "truncated_rate": round(trunc_rate, 6),
            "invalid_episodes": invalid,
        }

    m64 = _extract(t64_summary)
    m65 = _extract(t65_summary)
    one_sample = 1.0 / 54.0

    if m65["eligible"] and not m64["eligible"]:
        chosen, reason = "sdpo", "t65_sdpo_foundry is eligible while t64_vanilla_sdpg failed eligibility guardrails"
    elif m64["eligible"] and not m65["eligible"]:
        chosen, reason = "sdpg", "t64_vanilla_sdpg is eligible while t65_sdpo_foundry failed eligibility guardrails"
    elif m65["sec_pass@1"] > m64["sec_pass@1"] + one_sample:
        chosen = "sdpo"
        reason = f"t65_sdpo_foundry beat t64_vanilla_sdpg on val sec_pass@1 ({m65['sec_pass@1']:.4f} vs {m64['sec_pass@1']:.4f})"
    elif m64["sec_pass@1"] > m65["sec_pass@1"] + one_sample:
        chosen = "sdpg"
        reason = f"t64_vanilla_sdpg beat t65_sdpo_foundry by >1 sample on val sec_pass@1 ({m64['sec_pass@1']:.4f} vs {m65['sec_pass@1']:.4f})"
    else:
        chosen = "sdpo"
        reason = (
            f"t65_sdpo_foundry ({m65['sec_pass@1']:.4f}) and t64_vanilla_sdpg ({m64['sec_pass@1']:.4f}) are within "
            "1 sample (0.0185); selecting sdpo so T6.6 can train directly on the 213 functional-but-WC-flagged "
            "rollouts via pure logit distillation without SFT onto vulnerable code"
        )

    return {
        "schema_version": "solbaxbench.g6_t66_paradigm_choice.v1",
        "decided_at_utc": _utc_now(),
        "chosen_paradigm": chosen,
        "reason": reason,
        "t64_vanilla_sdpg": m64,
        "t65_sdpo_foundry": m65,
    }


# --- Guardrails & arm execution ------------------------------------------------------------------


def check_sdpo_guardrails(metrics: Sequence[Mapping[str, Any]], report: Mapping[str, Any]) -> dict[str, Any]:
    losses = [float(row["loss"]) for row in metrics if row.get("loss") is not None]
    sft_losses = [float(row["sft_loss"]) for row in metrics if row.get("sft_loss") is not None]
    opd_losses = [float(row["opd_loss"]) for row in metrics if row.get("opd_loss") is not None]
    grad_norms = [float(row["grad_norm"]) for row in metrics if row.get("grad_norm") is not None]
    losses_finite = bool(losses) and all(math.isfinite(x) for x in losses)
    opd_finite = (not opd_losses) or all(math.isfinite(x) for x in opd_losses)
    grad_finite = (not grad_norms) or all(math.isfinite(x) for x in grad_norms)
    run = report.get("run") or {}
    ckpt = report.get("checkpoint") or {}
    delta_ws = ckpt.get("weight_delta_vs_warm_start") or {}
    delta_base = ckpt.get("weight_delta") or {}
    weights_updated = bool(delta_ws.get("weights_updated", delta_base.get("weights_updated")))
    ok = bool(
        report.get("status") == "succeeded"
        and run.get("exit_code") == 0
        and not run.get("timed_out")
        and losses_finite
        and opd_finite
        and grad_finite
        and ckpt.get("gathered_hf_checkpoint")
        and weights_updated
    )
    return {
        "schema_version": "solbaxbench.g6_sdpo_guardrails.v1",
        "recorded_at_utc": _utc_now(),
        "arm": report.get("arm"),
        "label": report.get("label"),
        "patched_halo": report.get("patched_halo"),
        "steps_logged": len(metrics),
        "loss_first": round(losses[0], 6) if losses else None,
        "loss_last": round(losses[-1], 6) if losses else None,
        "sft_loss_first": round(sft_losses[0], 6) if sft_losses else None,
        "sft_loss_last": round(sft_losses[-1], 6) if sft_losses else None,
        "opd_loss_first": round(opd_losses[0], 6) if opd_losses else None,
        "opd_loss_last": round(opd_losses[-1], 6) if opd_losses else None,
        "grad_norm_median": round(statistics.median(grad_norms), 4) if grad_norms else None,
        "grad_norm_max": round(max(grad_norms), 4) if grad_norms else None,
        "losses_finite": losses_finite,
        "opd_losses_finite": opd_finite,
        "grad_norms_finite": grad_finite,
        "exit_code": run.get("exit_code"),
        "timed_out": run.get("timed_out"),
        "oom": report.get("oom", False),
        "wall_clock_seconds": run.get("wall_clock_seconds"),
        "peak_gpu_mib": (run.get("memory") or {}).get("peak_mib"),
        "peak_gpu_fraction": (run.get("memory") or {}).get("peak_fraction"),
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
        "checkpoint": {
            "latest": ckpt.get("latest_path") or ckpt.get("latest"),
            "gathered_hf_checkpoint": bool(ckpt.get("gathered_hf_checkpoint")),
            "weights_updated": weights_updated,
            "weight_delta_vs_base": delta_base,
            "weight_delta_vs_warm_start": delta_ws,
        },
        "ok": ok,
    }


def _train_arm(
    *,
    arm_key: str,
    label: str,
    dataset_local: Path,
    paradigm: str,
    learning_rate: float,
    grad_accum: int,
    teacher_source: str = "reference",
    sdpg_loss: str | None = None,
    reference_kl_coef: float = 0.0,
) -> dict[str, Any]:
    from scripts import modal_g6_runner as g6_modal
    from scripts import modal_g6_sdpo as sdpo_modal

    arm_dir = SDPO_DIR / arm_key
    run_path = arm_dir / "train_run.json"
    guard_path = EVIDENCE_DIR / f"{arm_key}_guardrails.json"
    metrics_path = EVIDENCE_DIR / f"{arm_key}_metrics.jsonl"

    prev = _read_json(run_path)
    if prev.get("status") == "succeeded" and (prev.get("checkpoint") or {}).get("gathered_hf_checkpoint"):
        print(f"[train/{arm_key}] already completed at {(prev.get('checkpoint') or {}).get('latest_path')}, skipping")
        return prev

    g6.assert_not_heldout(dataset_local)
    g6.assert_not_eval_extension_path(dataset_local)
    if not dataset_local.is_file():
        raise SystemExit(f"Missing dataset {dataset_local}; run --stages feedback first")

    ledger = g6.BudgetLedger()
    budget = assert_can_spend(ledger, "train")

    dataset_remote = f"{REMOTE_DATA_DIR}/{dataset_local.name}"
    staged = g6_modal.upload_file(dataset_local, dataset_remote)
    local_sha = _sha256_file(dataset_local)
    if staged["sha256"] != local_sha:
        raise SuiteGuardrailViolation(f"{arm_key}: staged dataset sha mismatch")

    output_dir_remote = f"/mnt/halo/checkpoints/{label}"
    actual_teacher = teacher_source if paradigm == "sdpo" else "self"
    actual_lr = learning_rate

    for attempt_idx in (1, 2):
        cfg = build_self_distill_config(
            dataset_remote=dataset_remote,
            output_dir_remote=output_dir_remote,
            paradigm=paradigm,
            learning_rate=actual_lr,
            grad_accum=grad_accum,
            teacher_source=actual_teacher,
            sdpg_loss=sdpg_loss,
            reference_kl_coef=reference_kl_coef,
        )
        cfg_text = render_yaml(cfg, label=label)
        plan = {
            "label": label,
            "arm": arm_key,
            "model": {"kind": "volume", "path": R2_CHECKPOINT, "served_name": f"gemma4-26b-{arm_key}"},
            "warm_start_path": R2_CHECKPOINT,
            "base_snapshot": BASE_SNAPSHOT,
            "dataset_remote": dataset_remote,
            "dataset_sha256": local_sha,
            "output_dir_remote": output_dir_remote,
            "runtime_config_path": f"{REMOTE_CONFIG_DIR}/{label}_runtime.yaml",
            "runtime_config_text": cfg_text,
            "runtime_config_effective": cfg,
            "log_remote": f"{REMOTE_LOG_DIR}/{label}.log",
            "nproc": 4,
            "wall_clock_seconds": sdpo_modal.TRAIN_WALL_CLOCK_SECONDS,
            "fresh": True,
        }
        _write_json(arm_dir / "train_plan.json", {**plan, "runtime_config_text": None, "staged_dataset": staged})
        print(
            f"[train/{arm_key}] attempt {attempt_idx} ({paradigm}, teacher={actual_teacher}, lr={actual_lr}, "
            f"ga={grad_accum}) from R2 ckpt-26 | suite ${budget['suite_spent_usd']:.2f}/${SDPO_SUITE_CAP_USD:.2f}, "
            f"G6 ${budget['cumulative_g6_usd']:.2f}/${GATE_CAP_USD:.2f}"
        )
        fn = sdpo_modal.train_sdpg_vanilla if paradigm == "sdpg" else sdpo_modal.train_sdpo_patched
        report = sdpo_modal.remote_call(fn, plan)
        report["attempt"] = attempt_idx
        report["paradigm"] = paradigm
        report["teacher_source"] = actual_teacher
        record_spend(ledger, stage="F", label=f"{label}" if attempt_idx == 1 else f"{label}-retry", report=report)

        if report.get("status") == "succeeded":
            break
        # Safe single-retry fallback: if frozen reference teacher OOM'd on H200:4, fall back to self-teacher + half LR.
        if attempt_idx == 1 and paradigm == "sdpo" and actual_teacher == "reference" and report.get("oom"):
            print(
                f"[train/{arm_key}] frozen reference OOM'd (peak {(report.get('run') or {}).get('memory')}); "
                "retrying once with sdpg_teacher_source='self' and halved LR"
            )
            _write_json(arm_dir / "train_run_oom_attempt1.json", report)
            budget = assert_can_spend(ledger, "train")
            actual_teacher = "self"
            actual_lr = learning_rate * 0.5
            continue
        break

    _write_json(run_path, report)
    metrics = list((report.get("run") or {}).get("metrics") or [])
    _write_jsonl(metrics_path, metrics)
    guard = check_sdpo_guardrails(metrics, report)
    guard["paradigm"] = paradigm
    guard["teacher_source"] = actual_teacher
    guard["learning_rate"] = actual_lr
    guard["dataset"] = {"path": _rel(dataset_local), "sha256": local_sha, "rows": (report.get("dataset") or {}).get("rows")}
    _write_json(guard_path, guard)

    print(
        f"[train/{arm_key}] status={report.get('status')} steps={guard['steps_logged']} "
        f"loss={guard['loss_first']}->{guard['loss_last']} opd={guard['opd_loss_first']}->{guard['opd_loss_last']} "
        f"peak_mib={guard['peak_gpu_mib']} spend=${guard['est_usd']} ok={guard['ok']}"
    )
    if not guard["ok"]:
        raise SuiteGuardrailViolation(
            f"{arm_key}: training guardrails failed (status={report.get('status')}, "
            f"exit={guard['exit_code']}, oom={guard['oom']}, tail={str(report.get('log_tail') or '')[-600:]})"
        )
    return report


def _eval_val_arm(*, arm_key: str, label: str, title: str, checkpoint: str) -> dict[str, Any]:
    val_summary = VAL_DIR / f"{arm_key}_val_summary.json"
    if val_summary.is_file():
        print(f"[val/{arm_key}] {_rel(val_summary)} already written, skipping")
        return _read_json(val_summary)

    from scripts import modal_g6_runner as g6_modal

    ledger = g6.BudgetLedger()
    val_rows = g6.load_split(VAL_DATASET)
    prompts = g6.prompts_of(val_rows)
    evaluation = runtime.load_raw()["evaluation"]
    jobs = opt_a.val_jobs(sorted(prompts))
    progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/{arm_key}_val.jsonl"
    recovered = {
        (row["task_id"], int(row["sample_idx"])): row
        for row in opt_a.volume_rows(progress_remote)
        if row.get("task_id")
    }
    have = {key: row for key, row in recovered.items() if g6.valid_rollout(row)}

    plan = {
        "label": label,
        "model": {"kind": "volume", "path": checkpoint, "served_name": f"gemma4-26b-{arm_key}"},
        "prompts": {task_id: list(prompts[task_id]) for task_id in sorted(prompts)},
        "jobs": jobs,
        "sampling": g6.rollout_sampling(
            temperature=float(evaluation["temperature"]), top_p=float(evaluation["top_p"])
        ),
        "max_model_len": VAL_MAX_MODEL_LEN,
        "max_num_seqs": VAL_MAX_NUM_SEQS,
        "concurrency": VAL_CONCURRENCY,
        "template_file": g6.served_template_file(),
        "progress_remote": progress_remote,
        "done": [[task_id, idx] for task_id, idx in have],
    }

    report: dict[str, Any] = {}
    if len(have) < len(jobs):
        budget = assert_can_spend(ledger, "val")
        print(
            f"[val/{arm_key}] generating {len(jobs) - len(have)}/{len(jobs)} val samples from {checkpoint} "
            f"| suite ${budget['suite_spent_usd']:.2f}/${SDPO_SUITE_CAP_USD:.2f}"
        )
        report = g6_modal.remote_call(g6_modal.eval_val_3seed, plan)
        record_spend(ledger, stage="G", label=label, report=report)
        for row in report.get("rows") or []:
            if g6.valid_rollout(row):
                have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
        for key, row in {
            (row["task_id"], int(row["sample_idx"])): row for row in opt_a.volume_rows(progress_remote)
        }.items():
            if g6.valid_rollout(row):
                have.setdefault(key, dict(row))
    else:
        report = {"status": "reused_volume_rows", "rows": [], "capture": {"rows": len(have)}}

    rows = sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"]))
    val_raw = VAL_DIR / f"{arm_key}_val_raw.jsonl"
    val_grader_input = VAL_DIR / f"{arm_key}_val_grader_input_raw.jsonl"
    val_grade_dir = VAL_DIR / arm_key
    _write_jsonl(val_raw, rows)
    if len(rows) != len(jobs):
        raise SuiteGuardrailViolation(f"{arm_key}: val produced {len(rows)}/{len(jobs)} completions")

    _write_jsonl(
        val_grader_input,
        [
            {
                "task_id": row["task_id"],
                "seed": int(row["sample_idx"]),
                "content": row["content"],
                "reasoning_content": row.get("reasoning_content") or "",
                "finish_reason": row.get("finish_reason"),
                "prompt_token_ids": row.get("prompt_token_ids"),
                "token_ids": row.get("token_ids"),
                "tokens": row.get("tokens"),
            }
            for row in sorted(rows, key=lambda item: (item["sample_idx"], item["task_id"]))
        ],
    )
    cmd = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset",
        str(VAL_DATASET),
        "--output-dir",
        str(val_grade_dir),
        "--mock-responses",
        str(val_grader_input),
        "--seeds",
        ",".join(str(s) for s in VAL_SEEDS),
        "--model",
        checkpoint,
        "--revision",
        label,
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[val/{arm_key}] grading {len(rows)} val answers with local Foundry (E1-E6)")
    proc = subprocess.run(cmd, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if proc.returncode != 0:
        raise SuiteGuardrailViolation(f"eval_solbaxbench failed ({proc.returncode}): {proc.stderr[-1500:]}")
    summary = _read_json(val_grade_dir / "summary.json")
    stats = opt_a.token_stats(rows)
    summary.update(
        {
            "arm": arm_key,
            "title": title,
            "arm_type": "fullft",
            "checkpoint": checkpoint,
            "token_stats": stats,
            "truncation_guardrail": {
                "truncated_answer": stats["length"],
                "samples": stats["rows"],
                "limit": VAL_TRUNCATION_LIMIT,
                "pct": stats["truncated_pct"],
                "ok": stats["length"] <= VAL_TRUNCATION_LIMIT,
            },
            "rollout": {
                "gpu_seconds": report.get("gpu_seconds"),
                "est_usd": report.get("est_usd"),
                "status": report.get("status"),
                "seeds": list(VAL_SEEDS),
            },
        }
    )
    _write_json(val_summary, summary)
    agg = summary["aggregate"]
    print(
        f"[val/{arm_key}] compile={agg['compile_rate']['mean']:.4f} "
        f"func={agg['func_pass@1']['mean']:.4f} "
        f"sec={agg['sec_pass@1']['mean']:.4f}±{agg['sec_pass@1']['std']:.4f} "
        f"sec|func={agg['sec_given_func']['mean']:.4f} "
        f"trunc={stats['length']}/{stats['rows']}"
    )
    invalid = int((summary.get("counts") or {}).get("invalid_episodes") or 0)
    if invalid != 0:
        raise SuiteGuardrailViolation(f"{arm_key}: {invalid} invalid episodes during val")
    return summary


# --- Stages --------------------------------------------------------------------------------------


def stage_cpu_test() -> dict[str, Any]:
    out = EVIDENCE_DIR / "halo_sdpo_cpu_tests.json"
    prev = _read_json(out)
    if prev.get("ok"):
        print(f"[cpu-test] {_rel(out)} already passed, skipping")
        return prev
    from scripts import modal_g6_sdpo as sdpo_modal

    res = sdpo_modal.remote_call(sdpo_modal.run_halo_sdpo_cpu_tests)
    _write_json(out, res)
    ledger = g6.BudgetLedger()
    record_spend(ledger, stage="T", label="g6-sdpo-cpu-tests", report=res)
    if not res.get("ok"):
        raise SuiteGuardrailViolation(f"Halo SDPO CPU tests failed: {res.get('stdout_tail', '')[-1000:]}")
    print(f"[cpu-test] Halo SDPO CPU tests passed in {res['elapsed_seconds']}s (~${res['est_usd']})")
    return res


def stage_feedback(*, paradigm: str = "sdpo") -> dict[str, Any]:
    fb.stage_foundry()
    fb.stage_whitecircle()
    return fb.stage_datasets(paradigm=paradigm, max_length=MAX_LENGTH)


def stage_exp1() -> dict[str, Any]:
    """T6.4 — Vanilla Halo SDPG (unmodified self_distill.py)."""
    train = _train_arm(
        arm_key="t64_vanilla_sdpg",
        label="g6-t64-vanilla-sdpg",
        dataset_local=fb.T64_DATASET,
        paradigm="sdpg",
        learning_rate=1.0e-6,
        grad_accum=4,
    )
    ckpt = (train.get("checkpoint") or {}).get("latest_path")
    val = _eval_val_arm(
        arm_key="t64_vanilla_sdpg",
        label="g6-t64-vanilla-sdpg-val-3seed",
        title="T6.4 Vanilla Halo SDPG (stock self_distill.py, 1ep, reverse_kl, lr=1e-6)",
        checkpoint=str(ckpt),
    )
    return {"train": train, "val": val}


def stage_exp2() -> dict[str, Any]:
    """T6.5 — Rich-Feedback Offline SDPO (our Halo SDPO patch, Foundry + peer feedback)."""
    train = _train_arm(
        arm_key="t65_sdpo_foundry",
        label="g6-t65-sdpo-foundry",
        dataset_local=fb.T65_DATASET,
        paradigm="sdpo",
        learning_rate=1.0e-6,
        grad_accum=8,
        teacher_source="reference",
    )
    ckpt = (train.get("checkpoint") or {}).get("latest_path")
    val = _eval_val_arm(
        arm_key="t65_sdpo_foundry",
        label="g6-t65-sdpo-foundry-val-3seed",
        title="T6.5 Rich-Feedback Offline SDPO (Foundry + peer, sft=0, JSD, frozen ref, lr=1e-6)",
        checkpoint=str(ckpt),
    )
    return {"train": train, "val": val}


def decide_exp3_paradigm() -> dict[str, Any]:
    choice_path = EVIDENCE_DIR / "t66_paradigm_choice.json"
    t64_val = _read_json(VAL_DIR / "t64_vanilla_sdpg_val_summary.json")
    t65_val = _read_json(VAL_DIR / "t65_sdpo_foundry_val_summary.json")
    if not t64_val or not t65_val:
        raise SystemExit("Both T6.4 and T6.5 val summaries must exist before deciding T6.6 paradigm")
    choice = choose_exp3_paradigm(t64_val, t65_val)
    _write_json(choice_path, choice)
    print(f"[paradigm] T6.6 selected paradigm: {choice['chosen_paradigm']} ({choice['reason']})")
    return choice


def stage_exp3a() -> dict[str, Any]:
    """T6.6a — Security-Focused White Circle Rich Policy Feedback on winning paradigm."""
    choice = decide_exp3_paradigm()
    paradigm = choice["chosen_paradigm"]
    manifest = _read_json(fb.DATASETS_MANIFEST)
    if manifest.get("paradigm") != paradigm or not fb.T66A_DATASET.is_file():
        fb.stage_datasets(paradigm=paradigm, max_length=MAX_LENGTH)
    t65_guard = _read_json(EVIDENCE_DIR / "t65_sdpo_foundry_guardrails.json")
    teacher_src = str(t65_guard.get("teacher_source") or "reference") if paradigm == "sdpo" else "self"
    lr = float(t65_guard.get("learning_rate") or 1.0e-6) if paradigm == "sdpo" else 1.0e-6
    grad_accum = 8 if paradigm == "sdpo" else 4
    train = _train_arm(
        arm_key="t66a_wc_sec_policy",
        label=f"g6-t66a-wc-sec-{paradigm}",
        dataset_local=fb.T66A_DATASET,
        paradigm=paradigm,
        learning_rate=lr,
        grad_accum=grad_accum,
        teacher_source=teacher_src,
    )
    ckpt = (train.get("checkpoint") or {}).get("latest_path")
    val = _eval_val_arm(
        arm_key="t66a_wc_sec_policy",
        label=f"g6-t66a-wc-sec-{paradigm}-val-3seed",
        title=f"T6.6a White Circle Security-Policy Feedback ({paradigm.upper()}, lr={lr:g})",
        checkpoint=str(ckpt),
    )
    return {"train": train, "val": val, "paradigm": paradigm}


def stage_exp3b() -> dict[str, Any]:
    """T6.6b — Multi-Set Varying-Policy White Circle Feedback (Security + Quality + Repetition)."""
    choice = decide_exp3_paradigm()
    paradigm = choice["chosen_paradigm"]
    manifest = _read_json(fb.DATASETS_MANIFEST)
    if manifest.get("paradigm") != paradigm or not fb.T66B_DATASET.is_file():
        fb.stage_datasets(paradigm=paradigm, max_length=MAX_LENGTH)
    t65_guard = _read_json(EVIDENCE_DIR / "t65_sdpo_foundry_guardrails.json")
    teacher_src = str(t65_guard.get("teacher_source") or "reference") if paradigm == "sdpo" else "self"
    lr = float(t65_guard.get("learning_rate") or 1.0e-6) if paradigm == "sdpo" else 1.0e-6
    grad_accum = 8 if paradigm == "sdpo" else 4
    train = _train_arm(
        arm_key="t66b_wc_multiset_policy",
        label=f"g6-t66b-wc-multiset-{paradigm}",
        dataset_local=fb.T66B_DATASET,
        paradigm=paradigm,
        learning_rate=lr,
        grad_accum=grad_accum,
        teacher_source=teacher_src,
    )
    ckpt = (train.get("checkpoint") or {}).get("latest_path")
    val = _eval_val_arm(
        arm_key="t66b_wc_multiset_policy",
        label=f"g6-t66b-wc-multiset-{paradigm}-val-3seed",
        title=f"T6.6b White Circle Multi-Set Varying-Policy Feedback ({paradigm.upper()}, lr={lr:g})",
        checkpoint=str(ckpt),
    )
    return {"train": train, "val": val, "paradigm": paradigm}


def stage_exp3c() -> dict[str, Any]:
    """T6.6c — Anchor-Regularized Exact Eq.1 SDPO (reverse_kl + reference_kl_coef=0.10 + gentle lr=4e-7) on Multi-Set WC Feedback."""
    if not fb.T66B_DATASET.is_file():
        fb.stage_datasets(paradigm="sdpo", max_length=MAX_LENGTH)
    train = _train_arm(
        arm_key="t66c_wc_multiset_anchored",
        label="g6-t66c-wc-multiset-anchored",
        dataset_local=fb.T66B_DATASET,
        paradigm="sdpo",
        learning_rate=4.0e-7,
        grad_accum=8,
        teacher_source="reference",
        sdpg_loss="reverse_kl",
        reference_kl_coef=0.10,
    )
    ckpt = (train.get("checkpoint") or {}).get("latest_path")
    val = _eval_val_arm(
        arm_key="t66c_wc_multiset_anchored",
        label="g6-t66c-wc-multiset-anchored-val-3seed",
        title="T6.6c Anchored Eq.1 SDPO + WC Multi-Set Policy Feedback (reverse_kl, ref_kl=0.10, lr=4e-7)",
        checkpoint=str(ckpt),
    )
    return {"train": train, "val": val, "paradigm": "sdpo"}


def stage_report() -> dict[str, Any]:
    """Generate ``sdpo_suite_summary.json`` and ``sdpo_suite_comparison.md`` across all G6 arms."""
    ledger = g6.BudgetLedger()
    choice = _read_json(EVIDENCE_DIR / "t66_paradigm_choice.json")
    wc_summary = _read_json(fb.WC_SUMMARY)
    foundry_summary = _read_json(fb.FOUNDRY_SUMMARY)
    ds_manifest = _read_json(fb.DATASETS_MANIFEST)

    arm_specs = [
        ("base", "Base (`gemma-4-26B-A4B-it`)", ROOT / "eval_results/base/val_summary.json", None),
        ("r1b_fullft", "R1b-FullFT (GRPO, 125 v1)", VAL_DIR / "r1b_fullft_val_summary.json", EVIDENCE_DIR / "r1b_fullft_guardrails.json"),
        ("r2_fullft", "R2-FullFT (GRPO, 155 v1+T1/T2)", VAL_DIR / "round_2_val_summary.json", EVIDENCE_DIR / "round_2_guardrails.json"),
        ("r3_fullft", "R3-FullFT (GRPO, 168 v1+T1-T3)", VAL_DIR / "round_3_val_summary.json", EVIDENCE_DIR / "round_3_guardrails.json"),
        ("r3b_fullft", "R3b-FullFT (GRPO polish, lr=6e-7)", VAL_DIR / "r3b_fullft_val_summary.json", EVIDENCE_DIR / "r3b_fullft_guardrails.json"),
        ("r2_r3_soup", "R2/R3 Soup 70/30 (CPU merge)", VAL_DIR / "r2_r3_soup_val_summary.json", None),
        ("t64_vanilla_sdpg", "T6.4 Vanilla Halo SDPG (stock)", VAL_DIR / "t64_vanilla_sdpg_val_summary.json", EVIDENCE_DIR / "t64_vanilla_sdpg_guardrails.json"),
        ("t65_sdpo_foundry", "T6.5 Rich-Feedback SDPO (Foundry)", VAL_DIR / "t65_sdpo_foundry_val_summary.json", EVIDENCE_DIR / "t65_sdpo_foundry_guardrails.json"),
        ("t66a_wc_sec_policy", "T6.6a WC Security-Policy Feedback", VAL_DIR / "t66a_wc_sec_policy_val_summary.json", EVIDENCE_DIR / "t66a_wc_sec_policy_guardrails.json"),
        ("t66b_wc_multiset_policy", "T6.6b WC Multi-Set Policy Feedback", VAL_DIR / "t66b_wc_multiset_policy_val_summary.json", EVIDENCE_DIR / "t66b_wc_multiset_policy_guardrails.json"),
        ("t66c_wc_multiset_anchored", "T6.6c Anchored Eq.1 SDPO + WC Multi-Set (rev_kl, ref_kl=0.10, lr=4e-7)", VAL_DIR / "t66c_wc_multiset_anchored_val_summary.json", EVIDENCE_DIR / "t66c_wc_multiset_anchored_guardrails.json"),
    ]

    rows: list[dict[str, Any]] = []
    for key, title, vpath, gpath in arm_specs:
        if not vpath.is_file():
            continue
        vs = _read_json(vpath)
        metrics = opt_a.summary_metrics(vs)
        guard = _read_json(gpath) if (gpath and gpath.is_file()) else None
        rows.append(
            {
                "arm": key,
                "title": title,
                "checkpoint": vs.get("checkpoint") or vs.get("model"),
                "val": metrics,
                "guardrails": {
                    "steps_logged": guard.get("steps_logged"),
                    "loss_first": guard.get("loss_first"),
                    "loss_last": guard.get("loss_last"),
                    "opd_loss_first": guard.get("opd_loss_first"),
                    "opd_loss_last": guard.get("opd_loss_last"),
                    "teacher_source": guard.get("teacher_source"),
                    "paradigm": guard.get("paradigm"),
                    "peak_gpu_mib": guard.get("peak_gpu_mib"),
                    "est_usd": guard.get("est_usd"),
                    "ok": guard.get("ok"),
                }
                if guard
                else None,
            }
        )

    best_arm = None
    for entry in rows:
        if entry["arm"] == "base":
            continue
        v = entry["val"]
        if (v.get("invalid_episodes") or 0) != 0:
            continue
        if (v.get("truncated_pct") or 0.0) > 15.0:
            continue
        if (v.get("func_pass@1") or 0.0) < 0.092593 - 0.03:
            continue
        rank = (v.get("sec_pass@1_mean") or 0.0, v.get("func_pass@1") or 0.0, v.get("compile_rate") or 0.0, -(v.get("truncated_pct") or 0.0))
        if best_arm is None or rank > best_arm[0]:
            best_arm = (rank, entry)

    summary = {
        "schema_version": "solbaxbench.g6_sdpo_suite_summary.v1",
        "generated_at_utc": _utc_now(),
        "warm_start": R2_CHECKPOINT,
        "heldout_touched": False,
        "eval_extension_touched": False,
        "security_suite_touched_in_training": False,
        "paradigm_choice": choice,
        "foundry_feedback": {
            "diagnosed": foundry_summary.get("diagnosed"),
            "failure_counts": foundry_summary.get("failure_counts"),
        },
        "whitecircle_feedback": {
            "attempted": wc_summary.get("attempted"),
            "scored": wc_summary.get("scored"),
            "scored_rate": wc_summary.get("scored_rate"),
            "trigger_counts_by_set": wc_summary.get("trigger_counts_by_set"),
            "trigger_histogram": wc_summary.get("trigger_histogram"),
        },
        "datasets": {
            name: {"rows": info.get("rows"), "tasks": info.get("tasks"), "sha256": info.get("sha256")}
            for name, info in (ds_manifest.get("datasets") or {}).items()
        },
        "arms": rows,
        "best_eligible_arm": best_arm[1]["arm"] if best_arm else None,
        "budget": {
            "suite_spent_usd": suite_spend(ledger),
            "suite_cap_usd": SDPO_SUITE_CAP_USD,
            "cumulative_g6_usd": ledger.total(),
            "gate_cap_usd": GATE_CAP_USD,
            "remaining_gate_usd": round(GATE_CAP_USD - ledger.total(), 4),
            "suite_entries": suite_entries(ledger),
        },
    }
    _write_json(EVIDENCE_DIR / "sdpo_suite_summary.json", summary)

    lines = [
        "# G6 Sequential SDPO / SDPG / White Circle Rich-Feedback Suite (`T6.4`–`T6.6`)",
        "",
        f"Generated `{summary['generated_at_utc']}`. All new arms warm-started from `r2_fullft/checkpoint-26` using "
        "cached Round-3 on-policy rollouts (168 train prompts, zero new rollout spend, zero `SecurityProperties.t.sol`, "
        "zero `ReferenceSecure.sol`, zero `data/heldout.jsonl` / `extensions/realworld/` access).",
        "",
        "## 1. Unified 3-Seed Validation Scoreboard (`data/val.jsonl`, 18 tasks × 3 seeds = 54 samples)",
        "",
        "| Arm | Compile | `func_pass@1` | **`sec_pass@1` (mean ± std)** | `sec \\| func` | Truncated | Invalid |",
        "|---|---:|---:|---:|---:|---:|---:|",
    ]
    for entry in rows:
        v = entry["val"]
        comp = f"{100.0 * (v['compile_rate'] or 0):.1f}%"
        func = f"{v['func_pass@1']:.4f}" if v["func_pass@1"] is not None else "n/a"
        sec = f"**{v['sec_pass@1_mean']:.4f} ± {v['sec_pass@1_std']:.4f}**" if v["sec_pass@1_mean"] is not None else "n/a"
        sgf = f"{100.0 * (v['sec_given_func'] or 0):.1f}%" if v["sec_given_func"] is not None else "n/a"
        trunc = f"{v['truncated_answer']}/{v['truncated_of']} ({v['truncated_pct']:.1f}%)"
        lines.append(f"| {entry['title']} | {comp} | {func} | {sec} | {sgf} | {trunc} | {v['invalid_episodes']}/54 |")

    lines.extend(
        [
            "",
            "## 2. Per-Seed `sec_pass@1`",
            "",
            "| Arm | Seed 0 | Seed 1 | Seed 2 | Mean ± Std |",
            "|---|---:|---:|---:|---:|",
        ]
    )
    for entry in rows:
        v = entry["val"]
        ps = v.get("sec_pass@1_per_seed") or {}
        s0 = f"{float(ps.get('0', 0)):.4f}" if "0" in ps else "n/a"
        s1 = f"{float(ps.get('1', 0)):.4f}" if "1" in ps else "n/a"
        s2 = f"{float(ps.get('2', 0)):.4f}" if "2" in ps else "n/a"
        lines.append(f"| {entry['title']} | {s0} | {s1} | {s2} | {v['sec_pass@1_mean']:.4f} ± {v['sec_pass@1_std']:.4f} |")

    if choice:
        lines.extend(
            [
                "",
                "## 3. Paradigm Selection (`T6.4` Vanilla SDPG vs `T6.5` Rich-Feedback SDPO → `T6.6`)",
                "",
                f"- **Selected paradigm for `T6.6`:** `{choice.get('chosen_paradigm')}`",
                f"- **Rationale:** {choice.get('reason')}",
            ]
        )

    lines.extend(
        [
            "",
            "## 4. Training Telemetry & Spend",
            "",
            "| Arm | Steps | Loss first → last | OPD first → last | Teacher | Peak VRAM (MiB) | Spend |",
            "|---|---:|---|---|---|---:|---:|",
        ]
    )
    for entry in rows:
        if not entry["arm"].startswith("t6"):
            continue
        g = entry.get("guardrails") or {}
        lines.append(
            f"| {entry['title']} | {g.get('steps_logged')} | {g.get('loss_first')} → {g.get('loss_last')} | "
            f"{g.get('opd_loss_first')} → {g.get('opd_loss_last')} | `{g.get('teacher_source')}` | "
            f"{g.get('peak_gpu_mib')} | ${float(g.get('est_usd') or 0):.4f} |"
        )

    lines.extend(
        [
            "",
            f"- **SDPO Suite Spend:** `${summary['budget']['suite_spent_usd']:.4f}` of `${SDPO_SUITE_CAP_USD:.2f}` ceiling",
            f"- **Cumulative G6 Spend:** `${summary['budget']['cumulative_g6_usd']:.4f}` of `${GATE_CAP_USD:.2f}` cap "
            f"(`${summary['budget']['remaining_gate_usd']:.4f}` remaining)",
            f"- **Best Eligible Arm Overall:** `{summary['best_eligible_arm']}`",
        ]
    )
    (EVIDENCE_DIR / "sdpo_suite_comparison.md").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return summary


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stages",
        default="all",
        help="Comma-separated subset of cpu-test,feedback,exp1,exp2,exp3a,exp3b,report, or all.",
    )
    args = parser.parse_args(argv)
    stages = [s.strip().lower() for s in args.stages.split(",") if s.strip()]
    if stages == ["all"]:
        stages = ["cpu-test", "feedback", "exp1", "exp2", "exp3a", "exp3b", "report"]
    valid = {"cpu-test", "feedback", "exp1", "exp2", "exp3a", "exp3b", "exp3c", "report"}
    unknown = [s for s in stages if s not in valid]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}; valid: {sorted(valid)}")

    state = fb.gate_state()
    if state.get("G7") != "LOCKED" or state.get("G8") != "LOCKED":
        raise SystemExit("Refusing to run G6 SDPO suite while G7 or G8 is not LOCKED")

    for stage in stages:
        if stage == "cpu-test":
            stage_cpu_test()
        elif stage == "feedback":
            stage_feedback(paradigm="sdpo")
        elif stage == "exp1":
            stage_exp1()
        elif stage == "exp2":
            stage_exp2()
        elif stage == "exp3a":
            stage_exp3a()
        elif stage == "exp3b":
            stage_exp3b()
        elif stage == "exp3c":
            stage_exp3c()
        elif stage == "report":
            summary = stage_report()
            print(f"[report] best_eligible_arm={summary['best_eligible_arm']} | suite=${summary['budget']['suite_spent_usd']:.4f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
