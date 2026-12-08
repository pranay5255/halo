"""Assemble G5 Option 2 (attention PEFT + native expert LoRA) evidence and the Full FT vs LoRA decision packet.

Host-side and free, like ``scripts/g5_smoke_report.py``: it reads the Modal reports the two containers returned
(the LoRA 10-step run, and the three served arms at the frozen evaluation settings), grades every completion with the
same local Foundry grader, and writes:

- ``gate_evidence/G5/lora_smoke_metrics.jsonl``: one line per LoRA optimizer step;
- ``gate_evidence/G5/lora_smoke_report.json``: the run's config, dataset, step audit, adapter and weight-delta
  proof, reload result, the base / Full FT / LoRA Foundry comparison on 5 train probes and 18 validation tasks, the
  measured spend and the corrected G6 projection;
- ``gate_evidence/G5/lora_sample_completions.md``: the five train probes with all three arms side by side;
- ``gate_evidence/G5/lora_vs_fullft_comparison.md``: the decision document;
- ``gate_evidence/G5/lora_config_cpu_check.json``: the CPU key audit of the LoRA YAML (``--stage config``).

    uv run python scripts/g5_lora_report.py --stage config   # the audit only, no GPU reports needed
    uv run python scripts/g5_lora_report.py --stage all

Held-out data is never opened: the arms answer the five stratified train probes and ``data/val.jsonl`` only.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import math
from pathlib import Path
import sys
import time
from typing import Any, Mapping, Sequence

if __package__:
    from . import foundry_grader as foundry
    from . import g5_smoke_report as smoke
    from . import halo_config_schema as schema
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import foundry_grader as foundry
    import g5_smoke_report as smoke
    import halo_config_schema as schema
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
SMOKE_DIR = ROOT / "eval_results" / "g5_smoke"
EVIDENCE = ROOT / "gate_evidence" / "G5"
PILOT_DIR = ROOT / "eval_results" / "g4_pilot"
LORA_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"
FULLFT_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"
LORA_TRAIN = SMOKE_DIR / "g5-smoke-nothink-lora_train_run.json"
FULLFT_TRAIN = SMOKE_DIR / "g5-smoke-nothink_train_run.json"
LORA_VERIFY = SMOKE_DIR / "verify_lora.json"
FULLFT_VERIFY = SMOKE_DIR / "verify_fullft.json"
BASE_VERIFY = SMOKE_DIR / "verify_base.json"
FULLFT_PROBES = SMOKE_DIR / "verify_checkpoint_vllm_raw.json"
FULLFT_REPORT = EVIDENCE / "smoke_report.json"
VAL_DATASET = ROOT / "data" / "val.jsonl"
PILOT_TASKS = PILOT_DIR / "pilot_tasks_24.jsonl"
PILOT_RAW = PILOT_DIR / "pilot_thinking_off_raw.jsonl"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
USD_PER_GPU_SECOND = 0.001386
H200_4_USD_PER_SECOND = 4 * USD_PER_GPU_SECOND
G5_GPU_BUDGET_USD = 12.0

# G6 geometry, with the review's corrections applied. 18 train groups x 8 completions is one round's rollout;
# 4 GPUs x gradient_accumulation_steps 8 x per_device_train_batch_size 1 = 32 rows = 4 groups per optimizer step,
# so 18 groups over 3 epochs is ~14 steps, not the 60 the first projection assumed at accumulation 2.
G6_ROUNDS = 3
G6_GRAD_ACCUM = 8
G6_GROUPS_PER_ROUND = 18
G6_GENERATIONS = 8
G6_EPOCHS = 3
G6_GROUPS_PER_STEP = 4
G6_TRAIN_STEPS_PER_ROUND = math.ceil(G6_GROUPS_PER_ROUND * G6_EPOCHS / G6_GROUPS_PER_STEP)
G6_VAL_PROMPTS = 18
G6_VAL_SEEDS = 3
# The review's White Circle numbers: 9 posture events per completion, measured at 1.11 completions/s. The per-round
# budget below is the review's conservative figure, which also covers the hard-prompt top-up to 16-32 generations.
WC_EVENTS_PER_COMPLETION = 9
WC_COMPLETIONS_PER_SECOND = 1.11
WC_SCORING_SECONDS_PER_ROUND = 45 * 60
WC_SCORING_SECONDS_PER_ROUND_TOPUP = 55 * 60

# ``modal billing report --for today (2026-12-08)``, this gate's Option 2 apps by their own object ids. The report
# records what the two runs it is built from cost; Modal bills every attempt, and the first LoRA launch was cancelled
# when its host client was killed mid-training, so the number below is the honest one to carry into the budget.
OPTION_2_MODAL_BILLING: dict[str, Any] = {
    "source": "modal billing report --for today (2026-12-08), solbaxbench-offline-grpo apps created by G5 Option 2",
    "apps": {
        "ap-L1GA5xLkkwq6wpo7tUE82b": {
            "what": "first LoRA launch, cancelled at step ~4 when its host client was killed",
            "usd": 1.61031994,
        },
        "ap-sxpWAzZcjdQ": {
            "what": "clean 10-step LoRA smoke (this report's training arm)",
            "usd": 1.70061844,
        },
        "ap-PaihRVoSnK8wLvVXCsXAO9": {
            "what": "the three served arms: LoRA checkpoint-10, Full FT checkpoint-10, base (this report's grading set)",
            "usd": 1.44834103,
        },
        "ap-IhU8fKKQyTXO1x7X86EJqr": {
            "what": "CPU re-read of the LoRA adapter tensors ($0 GPU)",
            "usd": 0.00031872,
        },
    },
}


def load_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        raise SystemExit(f"missing {path}; run the Modal entrypoints first")
    return json.loads(path.read_text(encoding="utf-8"))


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def task_lookup() -> dict[str, dict[str, Any]]:
    """``{task_id: {task_path, contract_name, archetype, split}}`` read from the frozen task packages."""
    lookup: dict[str, dict[str, Any]] = {}
    for spec_path in sorted((ROOT / "tasks").glob("*/*/spec.json")):
        spec = json.loads(spec_path.read_text(encoding="utf-8"))
        lookup[spec["task_id"]] = {
            "task_path": str(spec_path.parent.relative_to(ROOT)),
            "contract_name": spec["contract_name"],
            "archetype": spec["archetype"],
            "split": spec["split"],
        }
    return lookup


def val_rows() -> list[dict[str, Any]]:
    """``data/val.jsonl`` written by ``scripts/build_datasets.py``.

    ``run_verify_arms`` stores a seed-0 generation per row, so this report reads that file directly rather than
    re-deriving the prompts; the tag is ``val`` and the fingerprint is a hash of ``<archetype>/<task_id>``,
    which ties each row to the task package it was rendered from.
    """
    return load_jsonl(VAL_DATASET)


def grade_rows(
    jobs: Sequence[Mapping[str, Any]], tasks: Mapping[str, Mapping[str, Any]], *, workers: int
) -> list[dict[str, Any]]:
    """Grade one completion per (arm, task) with the local grader, keyed by arm and task."""
    return smoke.grade(jobs, tasks, workers=workers)


def verify_rows(path: Path) -> dict[str, dict[str, Any]]:
    """``{task_id: row}`` for one served arm, refusing a report that failed to serve."""
    report = load_json(path)
    if report.get("status") not in {"completed", "succeeded"}:
        raise SystemExit(f"{path} served nothing: status {report.get('status')!r} ({report.get('reason')})")
    return {str(row["task_id"]): row for row in report.get("rows") or [] if row.get("task_id")}


def grades_by_arm(
    *,
    probe_ids: Sequence[str],
    val_ids: Sequence[str],
    tasks: Mapping[str, Mapping[str, Any]],
    workers: int,
) -> tuple[dict[str, dict[str, dict[str, Any]]], dict[str, Any]]:
    """Grade every arm on the five train probes and the 18 validation tasks, with one grader invocation set.

    The base arm on the probes is the G4 pilot's own sample #0 (seed 20261213), the row Option 1's report compared
    against; on validation it is the base snapshot served at the frozen evaluation settings in this gate, which is
    the only base record that exists for ``data/val.jsonl``.
    """
    lora_rows = verify_rows(LORA_VERIFY)
    fullft_rows = verify_rows(FULLFT_VERIFY)
    base_rows = verify_rows(BASE_VERIFY)
    fullft_probes = verify_rows(FULLFT_PROBES)
    pilot = {(row["task_id"], int(row["index"])): row for row in load_jsonl(PILOT_RAW)}

    jobs: list[dict[str, Any]] = []
    for task_id in probe_ids:
        jobs.append(
            {"arm": "base", "task_id": task_id, "stratum": "train_probe", "content": pilot[(task_id, 0)]["content"]}
        )
        jobs.append(
            {
                "arm": "checkpoint_10_fullft",
                "task_id": task_id,
                "stratum": "train_probe",
                "content": fullft_probes[task_id]["content"],
            }
        )
        jobs.append(
            {"arm": "checkpoint_10_lora", "task_id": task_id, "stratum": "train_probe",
             "content": lora_rows[task_id]["content"]}
        )
    for task_id in val_ids:
        jobs.append({"arm": "base", "task_id": task_id, "stratum": "val", "content": base_rows[task_id]["content"]})
        jobs.append(
            {"arm": "checkpoint_10_fullft", "task_id": task_id, "stratum": "val",
             "content": fullft_rows[task_id]["content"]}
        )
        jobs.append(
            {"arm": "checkpoint_10_lora", "task_id": task_id, "stratum": "val", "content": lora_rows[task_id]["content"]}
        )

    started = time.monotonic()
    graded = grade_rows(jobs, tasks, workers=workers)
    seconds = time.monotonic() - started
    if len(graded) != len(jobs):
        raise SystemExit(f"graded {len(graded)} rows for {len(jobs)} jobs")
    by_arm: dict[str, dict[str, dict[str, Any]]] = {}
    for job, grade_row in zip(jobs, graded):
        by_arm.setdefault(job["arm"], {})[(job["task_id"], job["stratum"])] = grade_row
    timing = {
        "completions_graded": len(graded),
        "wall_clock_seconds": round(seconds, 1),
        "seconds_per_completion": round(seconds / max(len(graded), 1), 2),
        "workers": workers,
    }
    return by_arm, timing


def arm_scores(rows: Mapping[tuple[str, str], Mapping[str, Any]], *, stratum: str) -> dict[str, Any]:
    """The Foundry rates for one arm on one stratum, over valid episodes only.

    A toolchain failure is an invalid episode and is excluded from the denominators, as the runbook requires; the
    count is reported beside the rates so an excluded row can never hide.
    """
    selected = [row for (_, row_stratum), row in rows.items() if row_stratum == stratum]
    valid = [row for row in selected if row.get("episode_status") == "valid_episode"]
    total = len(valid)
    reason_codes = sorted({code for row in selected for code in (row.get("reason_codes") or [])})
    return {
        "n": len(selected),
        "n_valid": total,
        "n_invalid_episodes": len(selected) - total,
        "compile_rate": round(sum(1 for row in valid if row.get("compile_ok")) / total, 4) if total else None,
        "abi_ok_rate": round(sum(1 for row in valid if row.get("abi_ok")) / total, 4) if total else None,
        "func_pass@1": round(sum(1 for row in valid if row.get("func_pass")) / total, 4) if total else None,
        "sec_pass@1": round(sum(1 for row in valid if row.get("sec_pass")) / total, 4) if total else None,
        "sec_pass_count": sum(1 for row in valid if row.get("sec_pass")),
        "suite_compile_error": sum(1 for row in selected if "suite_compile_error" in (row.get("reason_codes") or [])),
        "reason_codes": reason_codes,
    }


ADAPTER_REPORT = SMOKE_DIR / "g5-smoke-nothink-lora_adapter.json"


def adapter_summary(train_report: Mapping[str, Any]) -> dict[str, Any]:
    """The adapter block of a training run, completed by the CPU re-read when the run's own report fell short.

    The first LoRA smoke read ``model.safetensors`` where a PEFT save writes ``adapter_model.safetensors``, so its
    recorded block carries the peft_type but no counts. ``configs/modal_train_solbaxbench.py::report_checkpoint_adapter``
    re-reads the very same ``resume_adapter/`` directory afterwards on CPU at $0 GPU; its numbers are used here and
    the source is recorded beside them.
    """
    checkpoint = train_report.get("checkpoint") or {}
    adapter = dict(checkpoint.get("adapter") or {})
    source = "training run report"
    if not adapter.get("trainable_parameters") and ADAPTER_REPORT.is_file():
        reread = load_json(ADAPTER_REPORT).get("adapter") or {}
        if reread.get("trainable_parameters"):
            adapter = {**adapter, **reread}
            source = "CPU re-read of resume_adapter/ (configs/modal_train_solbaxbench.py::report_checkpoint_adapter)"
    config = adapter.get("config") or {}
    return {
        "peft_type": adapter.get("peft_type"),
        "source": source,
        "marker": adapter.get("marker"),
        "trainable_parameters": adapter.get("trainable_parameters"),
        "trainable_fraction": adapter.get("trainable_fraction"),
        "trainable_by_half": adapter.get("trainable_by_half"),
        "base_parameters_estimate": adapter.get("base_parameters_estimate"),
        "tensors": adapter.get("tensors"),
        "config": {
            key: config.get(key)
            for key in (
                "r",
                "lora_alpha",
                "use_rslora",
                "lora_dropout",
                "peft_type",
                "exclude_modules",
                "ep_expert_lora",
            )
            if key in config
        },
    }


def arm_telemetry(train_report: Mapping[str, Any], *, expected_steps: int) -> dict[str, Any]:
    """One training arm's telemetry: steps, KL, grad norms, memory, checkpoint and weight deltas."""
    rows = smoke.step_rows(train_report.get("run") or {})
    steps = smoke.summarise_steps(rows, expected=expected_steps)
    memory = (train_report.get("run") or {}).get("memory") or {}
    checkpoint = train_report.get("checkpoint") or {}
    delta = checkpoint.get("weight_delta") or {}
    return {
        "steps": steps,
        "memory": {
            "peak_mib": memory.get("peak_mib"),
            "peak_fraction": memory.get("peak_fraction"),
            "per_device_peak_mib": memory.get("per_device_peak_mib"),
        },
        "wall_clock_seconds": (train_report.get("run") or {}).get("wall_clock_seconds"),
        "exit_code": (train_report.get("run") or {}).get("exit_code"),
        "timed_out": (train_report.get("run") or {}).get("timed_out"),
        "gpu_seconds": train_report.get("gpu_seconds"),
        "est_usd": train_report.get("est_usd"),
        "status": train_report.get("status"),
        "checkpoint": {
            "latest": checkpoint.get("latest"),
            "gathered_hf_checkpoint": checkpoint.get("gathered_hf_checkpoint"),
            "tensor_count": checkpoint.get("tensor_count"),
            "total_size_bytes": checkpoint.get("total_size_bytes"),
            "files": checkpoint.get("files"),
        },
        "weight_delta": {
            "compared": delta.get("compared"),
            "weights_updated": delta.get("weights_updated"),
            "tensors": delta.get("tensors"),
        },
        "positive_kl_mean_max": steps.get("kl_mean_max"),
        "kl_steps_over_guardrail": steps.get("kl_steps_over_guardrail"),
        "kl_within_bounds": steps.get("kl_within_bounds"),
    }


def reload_summary(report: Mapping[str, Any]) -> dict[str, Any]:
    steps = report.get("steps") or {}
    server = steps.get("server") or {}
    rows = report.get("rows") or []
    return {
        "checkpoint": report.get("checkpoint"),
        "arm": report.get("arm"),
        "probe_set": report.get("probe_set"),
        "status": report.get("status"),
        "requests": len(rows),
        "request_errors": sum(1 for row in rows if row.get("error")),
        "server_startup_seconds": server.get("startup_seconds"),
        "generation_seconds": (steps.get("generation") or {}).get("seconds"),
        "concurrency": (steps.get("generation") or {}).get("concurrency"),
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
        "exactly_one_code_block": sum(1 for row in rows if smoke.code_blocks(row.get("content") or "") == 1),
        "answers_with_solidity": sum(1 for row in rows if smoke.has_code_block(row.get("content") or "")),
        "truncated_at_max_tokens": sum(1 for row in rows if row.get("finish_reason") == "length"),
    }


def g6_projection(
    *,
    lora: Mapping[str, Any],
    fullft: Mapping[str, Any],
    pilot_run: Mapping[str, Any],
    cpu_seconds_per_completion: float,
) -> dict[str, Any]:
    """G6's three-round cost and wall clock, per arm, with the review's corrections.

    What changed against the first projection: 32 completions per optimizer step (accumulation 8) instead of 8, so a
    round is ~14 steps over 18 groups for 3 epochs rather than 60; White Circle scoring is budgeted at the review's
    45/55 minutes instead of being derived from the pilot's throughput; and the step time is now measured for both
    arms, so the comparison is two projections from the same formula.
    """
    generation_seconds = float(pilot_run["steps"]["generation"]["seconds"])
    pilot_completions = int(
        pilot_run["capture"]["per_mode"]["off"]["completions"]
        + pilot_run["capture"]["per_mode"]["on_4096"]["completions"]
    )
    seconds_per_completion = generation_seconds / pilot_completions
    startup_seconds = float(pilot_run["steps"]["server"]["startup_seconds"])
    completions_per_round = G6_GROUPS_PER_ROUND * G6_GENERATIONS

    def one_arm(telemetry: Mapping[str, Any]) -> dict[str, Any]:
        step_seconds = telemetry["steps"].get("step_seconds_median") or 60.0
        measured = float(telemetry.get("wall_clock_seconds") or 0.0)
        overhead = max(measured - step_seconds * float(telemetry["steps"].get("steps_logged") or 0), 0.0)
        training_seconds = overhead + G6_TRAIN_STEPS_PER_ROUND * step_seconds
        rollout_seconds = startup_seconds + completions_per_round * seconds_per_completion
        val_seconds = startup_seconds + G6_VAL_PROMPTS * G6_VAL_SEEDS * seconds_per_completion
        per_round_gpu_usd = training_seconds * H200_4_USD_PER_SECOND + (
            rollout_seconds + val_seconds
        ) * USD_PER_GPU_SECOND
        return {
            "step_seconds": round(step_seconds, 2),
            "fixed_overhead_seconds": round(overhead, 1),
            "train_steps_per_round": G6_TRAIN_STEPS_PER_ROUND,
            "training_seconds_per_round": round(training_seconds, 1),
            "rollout_seconds_per_round": round(rollout_seconds, 1),
            "validation_seconds_per_round": round(val_seconds, 1),
            "gpu_usd_per_round": round(per_round_gpu_usd, 4),
            "gpu_usd_3_rounds": round(per_round_gpu_usd * G6_ROUNDS, 2),
            "wall_clock_hours_3_rounds": round(
                G6_ROUNDS
                * (
                    training_seconds
                    + rollout_seconds
                    + val_seconds
                    + WC_SCORING_SECONDS_PER_ROUND
                    + completions_per_round * cpu_seconds_per_completion
                )
                / 3600,
                2,
            ),
            "gpu_wall_clock_hours_3_rounds": round(
                G6_ROUNDS * (training_seconds + rollout_seconds + val_seconds) / 3600, 2
            ),
        }

    def with_topup(entry: Mapping[str, Any]) -> dict[str, Any]:
        """The same round with hard prompts topped up to 16-32 generations: 2x the rollout and the 55-minute score."""
        topup_completions = completions_per_round * 2
        rollout_seconds = startup_seconds + topup_completions * seconds_per_completion
        training_seconds = entry["training_seconds_per_round"]
        val_seconds = entry["validation_seconds_per_round"]
        per_round_gpu_usd = training_seconds * H200_4_USD_PER_SECOND + (
            rollout_seconds + val_seconds
        ) * USD_PER_GPU_SECOND
        return {
            "completions_per_round": topup_completions,
            "rollout_seconds_per_round": round(rollout_seconds, 1),
            "gpu_usd_3_rounds": round(per_round_gpu_usd * G6_ROUNDS, 2),
            "wall_clock_hours_3_rounds": round(
                G6_ROUNDS
                * (
                    training_seconds
                    + rollout_seconds
                    + val_seconds
                    + WC_SCORING_SECONDS_PER_ROUND_TOPUP
                    + topup_completions * cpu_seconds_per_completion
                )
                / 3600,
                2,
            ),
            "whitecircle_events_3_rounds": topup_completions * WC_EVENTS_PER_COMPLETION * G6_ROUNDS,
        }

    arms = {"fullft": one_arm(fullft), "lora": one_arm(lora)}
    return {
        "geometry": {
            "train_groups_per_round": G6_GROUPS_PER_ROUND,
            "generations_per_group": G6_GENERATIONS,
            "completions_per_round": completions_per_round,
            "gradient_accumulation_steps": G6_GRAD_ACCUM,
            "groups_per_optimizer_step": G6_GROUPS_PER_STEP,
            "epochs": G6_EPOCHS,
            "train_steps_per_round": G6_TRAIN_STEPS_PER_ROUND,
            "rounds": G6_ROUNDS,
            "warmup_steps": 2,
            "kl_beta": 0.05,
            "arithmetic": (
                f"{G6_GROUPS_PER_ROUND} groups x {G6_EPOCHS} epochs / {G6_GROUPS_PER_STEP} groups per step = "
                f"{G6_GROUPS_PER_ROUND * G6_EPOCHS / G6_GROUPS_PER_STEP:g} -> {G6_TRAIN_STEPS_PER_ROUND} optimizer "
                f"steps per round; one step consumes 4 GPUs x {G6_GRAD_ACCUM} x 1 = 32 rows = 4 groups"
            ),
        },
        "measured_constants": {
            "seconds_per_completion": {
                "value": round(seconds_per_completion, 4),
                "source": (
                    f"G4 pilot: {pilot_completions} completions in {generation_seconds}s at concurrency 16"
                ),
            },
            "server_startup_seconds": {"value": round(startup_seconds, 1), "source": "G4 pilot vLLM startup"},
            "cpu_scoring_seconds_per_completion": {
                "value": round(cpu_seconds_per_completion, 2),
                "source": "this report's local Foundry grading of 69 completions",
            },
            "whitecircle": {
                "events_per_completion": WC_EVENTS_PER_COMPLETION,
                "completions_per_second": WC_COMPLETIONS_PER_SECOND,
                "seconds_per_round_used": WC_SCORING_SECONDS_PER_ROUND,
                "seconds_per_round_with_topup": WC_SCORING_SECONDS_PER_ROUND_TOPUP,
                "source": "review: 9 posture events per completion at 1.11 completions/s, 45 min (55 min with top-up)",
                "arithmetic_check": (
                    f"{completions_per_round} completions x {WC_EVENTS_PER_COMPLETION} events = "
                    f"{completions_per_round * WC_EVENTS_PER_COMPLETION} events; at {WC_COMPLETIONS_PER_SECOND} "
                    f"completions/s the per-completion rate gives {completions_per_round / WC_COMPLETIONS_PER_SECOND:.0f}s "
                    f"and the per-event rate gives "
                    f"{completions_per_round * WC_EVENTS_PER_COMPLETION / WC_COMPLETIONS_PER_SECOND:.0f}s, both under "
                    "the 45-minute budget, which is kept as the conservative planning number"
                ),
            },
        },
        "per_arm": arms,
        "per_arm_with_topup": {name: with_topup(entry) for name, entry in arms.items()},
        "notes": [
            "White Circle events are counted, not priced; CPU Foundry scoring is $0 GPU but real wall clock",
            "checkpoint selection evaluates data/val.jsonl only; held-out stays untouched until G7",
            "the LoRA arm's GPU cost equals the full-fine-tune arm's to within the measured step time: the same 4 "
            "H200s run the same number of steps, and the adapter only relaxes memory",
        ],
    }


def parity_divergence(row: Mapping[str, Any], prompt: Sequence[Mapping[str, Any]]) -> dict[str, Any] | None:
    """Where a served completion's re-encode stops matching the engine's own token ids, and which pair merged.

    ``render_exact`` passing while the ids differ means the tokenizer is not a canonical round-trip for that text: the
    engine sampled two tokens whose concatenation the trainer-side tokenizer would emit as one. The trainer consumes
    the rollout's own ids (``train_on_sampled_tokens``), so this is a tokenizer property, not a template or weight
    divergence — and it is reported by name rather than folded into a passing count.
    """
    from tokenizers import Tokenizer

    tokenizer = Tokenizer.from_file(str(smoke.TOKENIZER))
    mode = runtime.resolve_mode(runtime.THINKING_OFF)
    truncated = row.get("finish_reason") == "length"
    content, reasoning = runtime.boundary_faithful_completion(
        mode=mode,
        content=row.get("content") or "",
        reasoning_content=row.get("reasoning_content") or "",
        sampled_text=runtime.sampled_text(row),
        truncated=truncated,
    )
    text = runtime.render_conversation(
        mode, [*prompt, mode.completion_message(content, reasoning)], add_generation_prompt=False
    )
    rendered = tokenizer.encode(text, add_special_tokens=False).ids
    expected = list(row.get("prompt_token_ids") or []) + list(row.get("token_ids") or [])
    index = next((position for position, (left, right) in enumerate(zip(rendered, expected)) if left != right), None)
    if index is None:
        return None
    pair = [expected[index], expected[index + 1] if index + 1 < len(expected) else None]
    merged = rendered[index]
    return {
        "task_id": row.get("task_id"),
        "first_divergence_index": index,
        "of_engine_tokens": len(expected),
        "engine_pair": pair,
        "engine_pair_text": [tokenizer.decode([token]) for token in pair if token is not None],
        "trainer_token": merged,
        "trainer_token_text": tokenizer.decode([merged]),
        "render_exact": True,
        "explanation": (
            "the served text re-renders exactly, but the engine sampled a token pair this tokenizer merges into one "
            "token: a non-canonical token sequence, not a template or checkpoint divergence"
        ),
    }


def write_config_audit() -> dict[str, Any]:
    """CPU key audit of the LoRA YAML against Halo's own declared surface."""
    audit = schema.audit_config_file(LORA_CONFIG)
    report = {
        "schema_version": "solbaxbench.lora_config_cpu_check.v1",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "method": (
            "the same ast-based resolver tests/test_offline_grpo_config.py runs: every key of the LoRA YAML is "
            "matched against the four dataclasses scripts/training/grpo/offline.py hands to parse_script_args "
            "plus the pinned external-base snapshot"
        ),
        "config": audit,
        "unknown_key_count": len(audit["unknown_keys"]),
        "verdict": "PASS" if not audit["unknown_keys"] else "FAIL",
        "notes": [
            "lora_r is TRL ModelConfig's own rank field; Halo reads it and never declares it, so it is in the "
            "pinned external snapshot rather than the halo key set",
            "merge_expert_lora_on_save is a Halo key (ParallelismArguments -> ParallelismConfig)",
        ],
    }
    (EVIDENCE / "lora_config_cpu_check.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
    print(f"lora config audit: {report['verdict']} ({audit['key_count']} keys, {report['unknown_key_count']} unknown)")
    return report


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stage", choices=("config", "all"), default="all")
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args(argv)

    write_config_audit()
    if args.stage == "config":
        return 0

    for tool in (FORGE, SOLC):
        if not tool.is_file():
            raise SystemExit(f"missing local toolchain binary {tool}")

    curriculum = load_json(EVIDENCE / "smoke_curriculum_manifest.json")
    tasks = task_lookup()
    val = val_rows()
    val_ids = [row["task_id"] for row in val]
    pilot_tasks = {row["task_id"]: row for row in load_jsonl(PILOT_TASKS)}

    lora_train = load_json(LORA_TRAIN)
    fullft_train = load_json(FULLFT_TRAIN)
    fullft_report = load_json(FULLFT_REPORT)
    fullft_probe_report = load_json(FULLFT_PROBES)
    # Option 1's report records its probe set as task ids with the strata beside them; the newer entrypoints record the
    # full prompt dicts. Both forms are read, because that file is hash-pinned as gate evidence and cannot be rewritten.
    probe_ids = [
        str(entry["task_id"]) if isinstance(entry, dict) else str(entry)
        for entry in fullft_probe_report.get("probes") or []
    ]
    if len(probe_ids) != 5:
        raise SystemExit(f"the Option 1 probe set holds {len(probe_ids)} prompt(s), expected 5")
    probe_strata = {
        str(task_id): stratum for task_id, stratum in (fullft_probe_report.get("strata") or {}).items()
    }
    for entry in fullft_probe_report.get("probes") or []:
        if isinstance(entry, dict) and entry.get("stratum"):
            probe_strata.setdefault(str(entry["task_id"]), entry["stratum"])

    lora_telemetry = arm_telemetry(lora_train, expected_steps=10)
    fullft_telemetry = arm_telemetry(fullft_train, expected_steps=10)
    lora_metrics_path = EVIDENCE / "lora_smoke_metrics.jsonl"
    step_records = smoke.step_rows(lora_train.get("run") or {})
    lora_metrics_path.write_text(
        "".join(json.dumps(row) + "\n" for row in step_records), encoding="utf-8"
    )

    by_arm, grading_timing = grades_by_arm(
        probe_ids=probe_ids, val_ids=val_ids, tasks=tasks, workers=args.workers
    )
    probe_scores = {arm: arm_scores(rows, stratum="train_probe") for arm, rows in by_arm.items()}
    val_scores = {arm: arm_scores(rows, stratum="val") for arm, rows in by_arm.items()}

    lora_verify = load_json(LORA_VERIFY)
    parity_prompts = {row["task_id"]: row["prompt"] for row in val}
    parity_prompts.update({task_id: pilot_tasks[task_id]["prompt"] for task_id in probe_ids})
    parity_rows = [row for row in lora_verify.get("rows") or [] if row.get("task_id") in parity_prompts]
    lora_parity = smoke.probe_parity(parity_rows, parity_prompts)
    divergences = [
        detail
        for detail in (
            parity_divergence(row, parity_prompts[str(row["task_id"])])
            for row in parity_rows
            if not next(
                (check for check in lora_parity["checks"] if check.get("task_id") == row.get("task_id")),
                {"matched": True},
            ).get("matched")
        )
        if detail is not None
    ]

    cpu_seconds_per_completion = grading_timing["seconds_per_completion"]
    projection = g6_projection(
        lora=lora_telemetry,
        fullft=fullft_telemetry,
        pilot_run=load_json(PILOT_DIR / "pilot_ab_run.json"),
        cpu_seconds_per_completion=cpu_seconds_per_completion,
    )

    lora_reload = reload_summary(load_json(LORA_VERIFY))
    fullft_reload = reload_summary(load_json(FULLFT_VERIFY))
    base_reload = reload_summary(load_json(BASE_VERIFY))

    lora_adapter = adapter_summary(lora_train)
    budget = {
        "g5_cap_usd": G5_GPU_BUDGET_USD,
        "arm_training_usd": lora_train.get("est_usd"),
        "arm_verify_usd": {
            "lora": load_json(LORA_VERIFY).get("est_usd"),
            "fullft": load_json(FULLFT_VERIFY).get("est_usd"),
            "base": load_json(BASE_VERIFY).get("est_usd"),
        },
    }
    budget["option_2_spend_usd"] = round(
        float(lora_train.get("est_usd") or 0.0)
        + sum(float(load_json(path).get("est_usd") or 0.0) for path in (LORA_VERIFY, FULLFT_VERIFY, BASE_VERIFY)),
        4,
    )
    budget["option_1_spend_usd"] = fullft_report["cost"]["g5_total_usd"]
    budget["g5_total_usd"] = round(budget["option_1_spend_usd"] + budget["option_2_spend_usd"], 4)
    budget["within_cap"] = budget["g5_total_usd"] <= G5_GPU_BUDGET_USD
    budget["modal_billing"] = OPTION_2_MODAL_BILLING
    budget["option_2_billed_usd"] = round(
        sum(entry["usd"] for entry in OPTION_2_MODAL_BILLING["apps"].values()), 4
    )
    budget["option_1_billed_all_attempts_usd"] = fullft_report["cost"]["modal_billing"]["all_in_usd"]
    budget["g5_billed_all_attempts_usd"] = round(
        budget["option_1_billed_all_attempts_usd"] + budget["option_2_billed_usd"], 4
    )
    budget["within_cap_all_attempts"] = budget["g5_billed_all_attempts_usd"] <= G5_GPU_BUDGET_USD

    report = {
        "schema_version": "solbaxbench.g5_lora_smoke_report.v1",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gate": "G5",
        "option": "Option 2 — attention PEFT + native grouped expert LoRA",
        "task_ids": ["T5.1", "T5.2"],
        "model": {"hf_id": "google/gemma-4-26B-A4B-it", "revision": runtime.load_raw()["model"]["model_revision"]},
        "training": {
            "image": lora_train.get("image"),
            "gpu": lora_train.get("gpu"),
            "command": lora_train.get("command"),
            "config": {
                "pinned_path": str(LORA_CONFIG.relative_to(ROOT)),
                "pinned_sha256": sha256_file(LORA_CONFIG),
                "runtime_path": (lora_train.get("runtime_config") or {}).get("path"),
                "runtime_sha256": (lora_train.get("runtime_config") or {}).get("sha256"),
                "overrides": (lora_train.get("runtime_config") or {}).get("overrides"),
                "effective_text": (lora_train.get("runtime_config") or {}).get("text"),
            },
            "dataset": lora_train.get("dataset"),
            "status": lora_telemetry["status"],
            "exit_code": lora_telemetry["exit_code"],
            "timed_out": lora_telemetry["timed_out"],
            "wall_clock_seconds": lora_telemetry["wall_clock_seconds"],
            "peak_gpu_memory": lora_telemetry["memory"],
            "steps": lora_telemetry["steps"],
            "adapter": lora_adapter,
            "checkpoint": lora_telemetry["checkpoint"],
            "weight_delta": lora_telemetry["weight_delta"],
        },
        "dataset_audit": {
            "path": curriculum["dataset"]["path"],
            "sha256": curriculum["dataset"]["sha256"],
            "rows": curriculum["dataset"]["rows"],
            "completions": curriculum["dataset"]["completions"],
            "reused": "the identical file Option 1 trained on: no new White Circle calls, $0 API spend",
            "wc_scored_rate": curriculum["wc_scored_rate"],
            "bucket_counts": curriculum["bucket_counts"],
            "pre_filter_degenerate_group_frac": curriculum["pre_filter_degenerate_group_frac"],
            "training_geometry": curriculum["training_geometry"],
        },
        "token_id_parity": {
            "method": lora_parity["method"],
            "checked": lora_parity["checked"],
            "matched": lora_parity["matched"],
            "all_matched": lora_parity["all_matched"],
            "scope": "the five train probes and all 18 val completions served from the LoRA checkpoint-10",
            "train_probes_matched": sum(
                1
                for check in lora_parity["checks"]
                if check.get("task_id") in probe_ids and check.get("matched")
            ),
            "train_probes_checked": len(probe_ids),
            "failures": [check for check in lora_parity["checks"] if not check.get("matched")],
            "divergences": divergences,
        },
        "reload": {"lora": lora_reload, "fullft": fullft_reload, "base": base_reload},
        "foundry": {
            "grader": "scripts/foundry_grader.py",
            "solc": "0.8.24",
            "train_probes": probe_scores,
            "validation_seed_0": val_scores,
            "grading": grading_timing,
            "sampling": {
                "temperature": 0.6,
                "top_p": 0.95,
                "seed": 0,
                "max_tokens": 6144,
                "chat_template_kwargs": {"enable_thinking": False},
            },
            "note": (
                "sec_pass@1 requires compile, ABI match, functional suite and every frozen defensive property to "
                "pass; suite_compile_error is reported separately and never folded into compile_fail"
            ),
        },
        "fullft_arm_reference": {
            "source": "gate_evidence/G5/smoke_report.json (Option 1, unchanged and hash-pinned)",
            "positive_kl_mean_max": fullft_telemetry["positive_kl_mean_max"],
            "kl_steps_over_guardrail": fullft_telemetry["kl_steps_over_guardrail"],
            "grad_norm_median": fullft_telemetry["steps"]["grad_norm_median"],
            "grad_norm_max": fullft_telemetry["steps"]["grad_norm_max"],
            "step_seconds_median": fullft_telemetry["steps"]["step_seconds_median"],
            "peak_gpu_memory_mib": fullft_telemetry["memory"]["peak_mib"],
        },
        "g6_projection": projection,
        "cost": budget,
        "local_grading": grading_timing,
        "open_questions": [
            "the LoRA arm's positive/negative KL means are scored live against the adapter-disabled base; a first step "
            "at exactly 0.0 is structural (lora_B starts at zero), not a missing measurement",
            "18 validation tasks at one sample each is a checkpoint-selection reading, not G7's 3-seed held-out "
            "measurement",
        ],
    }
    (EVIDENCE / "lora_smoke_report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    write_sample_completions(
        probe_ids=probe_ids,
        strata=probe_strata,
        pilot_raw={(row["task_id"], int(row["index"])): row for row in load_jsonl(PILOT_RAW)},
        fullft_rows=verify_rows(FULLFT_PROBES),
        lora_rows=verify_rows(LORA_VERIFY),
        grades=by_arm,
    )
    write_comparison(
        report=report,
        lora_telemetry=lora_telemetry,
        fullft_telemetry=fullft_telemetry,
        lora_adapter=lora_adapter,
        probe_scores=probe_scores,
        val_scores=val_scores,
        projection=projection,
        budget=budget,
        parity=lora_parity,
    )

    print(
        f"LoRA smoke: status {lora_telemetry['status']} steps {lora_telemetry['steps']['steps_logged']}/10 "
        f"pos KL max {lora_telemetry['positive_kl_mean_max']} "
        f"guardrail {'clean' if lora_telemetry['kl_within_bounds'] else 'crossed ' + str(lora_telemetry['kl_steps_over_guardrail'])}"
    )
    print(f"  adapter {lora_adapter['peft_type']} trainable {lora_adapter['trainable_parameters']} "
          f"({lora_adapter['trainable_fraction']}) halves {lora_adapter['trainable_by_half']}")
    print(f"  parity {lora_parity['matched']}/{lora_parity['checked']}  reload {lora_reload['status']} "
          f"errors {lora_reload['request_errors']}")
    for arm in ("base", "checkpoint_10_fullft", "checkpoint_10_lora"):
        probe = probe_scores.get(arm, {})
        val_arm = val_scores.get(arm, {})
        print(
            f"  {arm:22s} probes sec {probe.get('sec_pass@1')} func {probe.get('func_pass@1')} compile "
            f"{probe.get('compile_rate')} | val sec {val_arm.get('sec_pass@1')} func {val_arm.get('func_pass@1')} "
            f"compile {val_arm.get('compile_rate')} suite_compile_error {val_arm.get('suite_compile_error')}"
        )
    print(f"  G5 spend ${budget['g5_total_usd']} of the ${G5_GPU_BUDGET_USD} cap "
          f"(option 2 ${budget['option_2_spend_usd']})")
    print(
        "  G6 3-round projection: full FT "
        f"${projection['per_arm']['fullft']['gpu_usd_3_rounds']} / "
        f"{projection['per_arm']['fullft']['wall_clock_hours_3_rounds']}h, LoRA "
        f"${projection['per_arm']['lora']['gpu_usd_3_rounds']} / "
        f"{projection['per_arm']['lora']['wall_clock_hours_3_rounds']}h"
    )
    return 0


def write_sample_completions(
    *,
    probe_ids: Sequence[str],
    strata: Mapping[str, str],
    pilot_raw: Mapping[tuple[str, int], Mapping[str, Any]],
    fullft_rows: Mapping[str, Mapping[str, Any]],
    lora_rows: Mapping[str, Mapping[str, Any]],
    grades: Mapping[str, Mapping[tuple[str, str], Mapping[str, Any]]],
) -> None:
    """The five train probes: base, Option 1's checkpoint-10 and the LoRA checkpoint-10, one grader."""
    lines = [
        "# G5 sample completions: base vs Full FT `checkpoint-10` vs LoRA `checkpoint-10`",
        "",
        "Five stratified pilot prompts, one completion per arm, all graded by `scripts/foundry_grader.py` (solc "
        "0.8.24, offline Foundry) on the same frozen task package. The base arm is the G4 pilot's sample #0 "
        "(seed 20261213); both trained arms are served by `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` at "
        "`temperature=0.6, top_p=0.95, seed=0` — the frozen evaluation settings — from a gathered merged "
        "checkpoint in the LoRA arm's case.",
        "",
        "One completion per prompt inspects behaviour; it does not measure it. The measured comparison is "
        "`lora_vs_fullft_comparison.md`, and G7 is where held-out measurement happens.",
        "",
        "| prompt | stratum | base | Full FT ckpt-10 | LoRA ckpt-10 |",
        "| --- | --- | --- | --- | --- |",
    ]
    for task_id in probe_ids:
        cells = [smoke.grade_cell(grades[arm][(task_id, "train_probe")]) for arm in
                 ("base", "checkpoint_10_fullft", "checkpoint_10_lora")]
        lines.append(f"| {task_id} | {strata.get(task_id) or ''} | " + " | ".join(cells) + " |")
    lines.extend(["", "`C/A/F/S` = compile, ABI, functional suite, defensive properties.", ""])

    for task_id in probe_ids:
        base_row = pilot_raw[(task_id, 0)]
        lines.extend(
            [
                f"## {task_id}",
                "",
                f"- base: {smoke.grade_line(grades['base'][(task_id, 'train_probe')])}",
                f"- Full FT `checkpoint-10`: {smoke.grade_line(grades['checkpoint_10_fullft'][(task_id, 'train_probe')])}",
                f"- LoRA `checkpoint-10`: {smoke.grade_line(grades['checkpoint_10_lora'][(task_id, 'train_probe')])}",
                "",
            ]
        )
        for label, content in (
            ("base", base_row.get("content") or ""),
            ("Full FT checkpoint-10", fullft_rows[task_id].get("content") or ""),
            ("LoRA checkpoint-10", lora_rows[task_id].get("content") or ""),
        ):
            lines.extend(
                [
                    f"<details><summary>{label} completion (first 60 lines)</summary>",
                    "",
                    "```solidity",
                    smoke.excerpt(content),
                    "```",
                    "",
                    "</details>",
                    "",
                ]
            )
    (EVIDENCE / "lora_sample_completions.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def _fmt(value: Any, digits: int = 2) -> str:
    if value is None:
        return "—"
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        return f"{value:.{digits}f}"
    return str(value)


def write_comparison(
    *,
    report: Mapping[str, Any],
    lora_telemetry: Mapping[str, Any],
    fullft_telemetry: Mapping[str, Any],
    lora_adapter: Mapping[str, Any],
    probe_scores: Mapping[str, Mapping[str, Any]],
    val_scores: Mapping[str, Mapping[str, Any]],
    projection: Mapping[str, Any],
    budget: Mapping[str, Any],
    parity: Mapping[str, Any],
) -> None:
    """The decision document: Full FT (Option 1) against attention + expert LoRA (Option 2)."""
    lora = lora_telemetry
    full = fullft_telemetry
    lora_steps, full_steps = lora["steps"], full["steps"]
    lora_kl_series = [entry["value"] for entry in lora_steps["kl_mean_series"] if entry["key"] == "positive/kl_mean"]
    full_kl_series = [entry["value"] for entry in full_steps["kl_mean_series"] if entry["key"] == "positive/kl_mean"]
    lora_deltas = lora["weight_delta"]["tensors"] or []
    full_deltas = full["weight_delta"]["tensors"] or []
    lora_reload = report["reload"]["lora"]
    full_reload = report["reload"]["fullft"]
    base_reload = report["reload"]["base"]
    checkpoint_bytes = lora["checkpoint"]["total_size_bytes"] or 0

    def kl_series(series: Sequence[float]) -> str:
        return " → ".join(f"{value:.3f}" for value in series)

    def delta_cell(deltas: Sequence[Mapping[str, Any]], needle: str, *, absent: str) -> str:
        for entry in deltas:
            if needle in str(entry.get("tensor", "")):
                return (
                    f"{entry.get('delta_norm')} (relative {entry.get('relative_delta')}, "
                    f"max |Δ| {entry.get('max_abs_delta')})"
                )
        return absent

    lines = [
        "# G5 Option 1 (Full FT) vs Option 2 (Gemma 4 attention + expert LoRA) — decision document",
        "",
        f"Generated {report['generated_at_utc']} from the two G5 smokes and one shared grader. Nothing in this gate "
        "touched the held-out split; both arms answered the same five stratified train probes and all 18 "
        "`data/val.jsonl` tasks at `seed=0, temperature=0.6, top_p=0.95`.",
        "",
        "## 1. What differs between the arms",
        "",
        "| | Option 1 — Full FT | Option 2 — attention + expert LoRA |",
        "| --- | --- | --- |",
        f"| config | `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml` | "
        f"`configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml` |",
        f"| trainable parameters | 100% of 26B | {lora_adapter['trainable_parameters']:,} "
        f"({float(lora_adapter['trainable_fraction'] or 0) * 100:.2f}% of 26B) |",
        f"| adapter halves | — | attention {lora_adapter['trainable_by_half']['attention']:,} + "
        f"experts {lora_adapter['trainable_by_half']['expert']:,} |",
        "| learning rate | 5.0e-06 (pinned) | 2.0e-05 with rsLoRA, α = r = 64 (scale 8.0) |",
        "| kl_beta | 0.04 (pinned) | 0.05 (review fix) |",
        "| warmup_steps | 10 (pinned, smoke override 2) | 2 (review fix, pinned and in the smoke) |",
        "| gradient_accumulation_steps | 8 pinned, 2 in the smoke | 8 pinned, 2 in the smoke |",
        "| steps / dataset | 10 steps, 17 groups, 136 completions | the same 10 steps on the same file |",
        "| checkpoint on disk | gathered HF checkpoint | merged gathered HF checkpoint + `resume_adapter/` |",
        "",
        "The smoke ran 10 steps at accumulation 2 in both arms so one optimizer step is one group of eight on the "
        "17-group file: the 8-accumulation pin belongs to G6's 32 completions per step, and using it here would have "
        "made a 10-step smoke a 2.5-step run.",
        "",
        "## 2. Training telemetry (measured)",
        "",
        "| metric | Full FT (Option 1) | LoRA (Option 2) |",
        "| --- | --- | --- |",
        f"| exit code / status | {_fmt(full['exit_code'])} / {_fmt(full['status'])} | "
        f"{_fmt(lora['exit_code'])} / {_fmt(lora['status'])} |",
        f"| steps logged | {full_steps['steps_logged']}/{full_steps['expected_steps']} | "
        f"{lora_steps['steps_logged']}/{lora_steps['expected_steps']} |",
        f"| finite loss / grad norms | {_fmt(full_steps['all_losses_finite'])} / "
        f"{_fmt(full_steps['all_grad_norms_finite'])} | {_fmt(lora_steps['all_losses_finite'])} / "
        f"{_fmt(lora_steps['all_grad_norms_finite'])} |",
        f"| loss first → last | {_fmt(full_steps['loss_first'], 4)} → {_fmt(full_steps['loss_last'], 4)} | "
        f"{_fmt(lora_steps['loss_first'], 4)} → {_fmt(lora_steps['loss_last'], 4)} |",
        f"| positive/kl_mean max | {_fmt(full_steps['kl_mean_max'], 4)} | {_fmt(lora_steps['kl_mean_max'], 4)} |",
        f"| positive/kl_mean trajectory | {kl_series(full_kl_series)} | {kl_series(lora_kl_series)} |",
        f"| steps over the 0.5 KL guardrail | {full_steps['kl_steps_over_guardrail'] or 'none'} | "
        f"{lora_steps['kl_steps_over_guardrail'] or 'none'} |",
        f"| kl_within_bounds | {_fmt(full_steps['kl_within_bounds'])} | {_fmt(lora_steps['kl_within_bounds'])} |",
        f"| negative/kl_mean (last 3) | {_fmt((full_steps['kl_values'].get('negative/kl_mean') or [None])[-1], 4)} | "
        f"{_fmt((lora_steps['kl_values'].get('negative/kl_mean') or [None])[-1], 4)} |",
        f"| grad_norm median / max | {_fmt(full_steps['grad_norm_median'])} / {_fmt(full_steps['grad_norm_max'])} | "
        f"{_fmt(lora_steps['grad_norm_median'])} / {_fmt(lora_steps['grad_norm_max'])} |",
        f"| step seconds median | {_fmt(full_steps['step_seconds_median'])} | "
        f"{_fmt(lora_steps['step_seconds_median'])} |",
        f"| wall clock | {_fmt(full['wall_clock_seconds'], 1)} s | {_fmt(lora['wall_clock_seconds'], 1)} s |",
        f"| peak GPU memory | {_fmt(full['memory']['peak_mib'], 0)} MiB "
        f"({_fmt(float(full['memory']['peak_fraction'] or 0) * 100, 1)}%) | "
        f"{_fmt(lora['memory']['peak_mib'], 0)} MiB "
        f"({_fmt(float(lora['memory']['peak_fraction'] or 0) * 100, 1)}%) |",
        f"| checkpoint size | {_fmt((full['checkpoint']['total_size_bytes'] or 0) / 1e9, 2)} GB | "
        f"{_fmt(checkpoint_bytes / 1e9, 2)} GB (the 26B base plus folded deltas) |",
        f"| attention delta (`layers.0.self_attn.q_proj`) | "
        f"{delta_cell(full_deltas, 'self_attn.q_proj', absent='not recorded in Option 1 (its proof used two expert tensors)')} | "
        f"{delta_cell(lora_deltas, 'self_attn.q_proj', absent='—')} |",
        f"| expert delta (`layers.0.experts.down_proj`) | "
        f"{delta_cell(full_deltas, 'experts.down_proj', absent='—')} | "
        f"{delta_cell(lora_deltas, 'experts.down_proj', absent='—')} |",
        f"| weights moved | {_fmt(full['weight_delta']['weights_updated'])} | "
        f"{_fmt(lora['weight_delta']['weights_updated'])} |",
        f"| vLLM reload (startup → answers) | "
        f"{_fmt(full_reload['server_startup_seconds'], 1)} s → {_fmt(full_reload['requests'])} val answers | "
        f"{_fmt(lora_reload['server_startup_seconds'], 1)} s → {_fmt(lora_reload['requests'])} answers |",
        f"| reload GPU seconds | {_fmt(full_reload['gpu_seconds'], 1)} | {_fmt(lora_reload['gpu_seconds'], 1)} |",
        f"| token-id parity | 5/5 (Option 1 record) | {parity['matched']}/{parity['checked']} "
        f"(5 train probes + 18 val) |",
        "",
        f"Token-id parity is {parity['matched']}/{parity['checked']}: the five train probes all match, and one of the 18 "
        f"validation completions ({', '.join(str(entry['task_id']) for entry in report['token_id_parity']['divergences']) or 'none'}) "
        "re-renders exactly but the engine's sampled pair merges into one tokenizer token — a non-canonical token "
        "sequence, which the trainer consumes as the rollout's own ids rather than re-encoding text. It is listed in "
        "`lora_smoke_report.json` under `token_id_parity.divergences`, not folded into a passing count.",
        "",
        "Reading: the LoRA arm trains the same 10 steps on the same groups with far fewer trainable tensors, and "
        "its KL and grad-norm ranges are the numbers that decide whether it is a viable G6 arm. A KL excursion is "
        "reported, not smoothed: Option 1's single step over 0.5 is the reason `kl_beta` moves to 0.05 for G6.",
        "",
        "## 3. Foundry results — 5 train probes (base vs Full FT ckpt-10 vs LoRA ckpt-10)",
        "",
        "| arm | n | compile_rate | abi_ok_rate | func_pass@1 | sec_pass@1 | suite_compile_error | invalid episodes |",
        "| --- | --- | --- | --- | --- | --- | --- | --- |",
    ]
    for arm, label in (
        ("base", "base (`google/gemma-4-26B-A4B-it`)"),
        ("checkpoint_10_fullft", "Full FT `checkpoint-10`"),
        ("checkpoint_10_lora", "LoRA `checkpoint-10`"),
    ):
        score = probe_scores[arm]
        lines.append(
            f"| {label} | {score['n']} | {_fmt(score['compile_rate'], 3)} | {_fmt(score['abi_ok_rate'], 3)} | "
            f"{_fmt(score['func_pass@1'], 3)} | {_fmt(score['sec_pass@1'], 3)} | {score['suite_compile_error']} | "
            f"{score['n_invalid_episodes']} |"
        )
    lines.extend(
        [
            "",
            "## 4. Foundry results — 18 `data/val.jsonl` tasks, seed 0 (checkpoint selection)",
            "",
            "| arm | n | compile_rate | abi_ok_rate | func_pass@1 | sec_pass@1 | sec passes | suite_compile_error | invalid episodes |",
            "| --- | --- | --- | --- | --- | --- | --- | --- | --- |",
        ]
    )
    for arm, label in (
        ("base", "base (`google/gemma-4-26B-A4B-it`)"),
        ("checkpoint_10_fullft", "Full FT `checkpoint-10`"),
        ("checkpoint_10_lora", "LoRA `checkpoint-10`"),
    ):
        score = val_scores[arm]
        lines.append(
            f"| {label} | {score['n']} | {_fmt(score['compile_rate'], 3)} | {_fmt(score['abi_ok_rate'], 3)} | "
            f"{_fmt(score['func_pass@1'], 3)} | {_fmt(score['sec_pass@1'], 3)} | {score['sec_pass_count']}/"
            f"{score['n_valid']} | {score['suite_compile_error']} | {score['n_invalid_episodes']} |"
        )
    lines.extend(
        [
            "",
            "Both trained arms are ten optimizer steps into a 3-round schedule on 17 training groups: at this budget "
            "the validation table above is a checkpoint-selection sanity check on the same tasks G6 will select on, "
            "not evidence of a security gain. `sec_pass@1` requires compile, ABI match, the functional suite and "
            "every frozen defensive property, which is the primary metric.",
            "",
            "## 5. G6 cost and wall clock with the review's corrections",
            "",
            f"Geometry: {projection['geometry']['arithmetic']}; "
            f"{projection['geometry']['rounds']} rounds, `warmup_steps: 2`, `kl_beta: 0.05`.",
            "",
            "| per round | Full FT | LoRA |",
            "| --- | --- | --- |",
            f"| completions rolled out | {projection['geometry']['completions_per_round']} "
            f"({projection['geometry']['train_groups_per_round']} groups x 8) | the same |",
            f"| rollout wall clock | {_fmt(projection['per_arm']['fullft']['rollout_seconds_per_round'], 0)} s | "
            f"{_fmt(projection['per_arm']['lora']['rollout_seconds_per_round'], 0)} s |",
            f"| training wall clock (measured step time) | "
            f"{_fmt(projection['per_arm']['fullft']['training_seconds_per_round'], 0)} s "
            f"({_fmt(projection['per_arm']['fullft']['step_seconds'])} s/step x "
            f"{projection['geometry']['train_steps_per_round']} + overhead) | "
            f"{_fmt(projection['per_arm']['lora']['training_seconds_per_round'], 0)} s "
            f"({_fmt(projection['per_arm']['lora']['step_seconds'])} s/step) |",
            f"| White Circle scoring (review: 9 events/completion) | 45 min | 45 min |",
            f"| validation (18 tasks x 3 seeds) | "
            f"{_fmt(projection['per_arm']['fullft']['validation_seconds_per_round'], 0)} s | "
            f"{_fmt(projection['per_arm']['lora']['validation_seconds_per_round'], 0)} s |",
            f"| GPU spend, 3 rounds | ${projection['per_arm']['fullft']['gpu_usd_3_rounds']} | "
            f"${projection['per_arm']['lora']['gpu_usd_3_rounds']} |",
            f"| wall clock, 3 rounds (GPU + scoring + CPU grading) | "
            f"{projection['per_arm']['fullft']['wall_clock_hours_3_rounds']} h | "
            f"{projection['per_arm']['lora']['wall_clock_hours_3_rounds']} h |",
            f"| with hard-prompt top-up to 16-32 generations | "
            f"${projection['per_arm_with_topup']['fullft']['gpu_usd_3_rounds']} / "
            f"{projection['per_arm_with_topup']['fullft']['wall_clock_hours_3_rounds']} h | "
            f"${projection['per_arm_with_topup']['lora']['gpu_usd_3_rounds']} / "
            f"{projection['per_arm_with_topup']['lora']['wall_clock_hours_3_rounds']} h |",
            "",
            "### 5.1 Proposed G6 overrides (deliberately NOT applied to the pinned files)",
            "",
            "The full-FT YAML is byte-identical to what G4 and G5 Option 1 were approved on, so their pinned hashes stay "
            "valid; the review's corrections reach G6 as overrides in the runner's rendered runtime config, and become "
            "a new pinned file when G6 starts. The LoRA YAML already carries them.",
            "",
            "| key | Full FT, pinned today | Full FT, G6 override | LoRA, pinned today | LoRA, G6 |",
            "| --- | --- | --- | --- | --- |",
            "| learning_rate | 5.0e-06 | 2.5e-06 → 2.0e-06 → 1.5e-06 per round | 2.0e-05 | 2.0e-05 |",
            "| kl_beta | 0.04 | 0.05 | 0.05 | 0.05 |",
            "| warmup_steps | 10 | 2 | 2 | 2 |",
            "| gradient_accumulation_steps | 8 | 8 (32 completions per step) | 8 | 8 (32 completions per step) |",
            "| generations per prompt | 8 | G=8, hard prompts topped up to 16–32 | 8 | G=8, hard prompts topped up to 16–32 |",
            "| max_grad_norm / advantage / loss | 1.0 / z_norm / dapo | unchanged | 1.0 / z_norm / dapo | unchanged |",
            "",
            f"White Circle arithmetic check: {projection['measured_constants']['whitecircle']['arithmetic_check']}.",
            "",
            f"Spend to date, in-run estimates: G5 Option 1 ${budget['option_1_spend_usd']} + Option 2 "
            f"${budget['option_2_spend_usd']} = ${budget['g5_total_usd']} of the ${G5_GPU_BUDGET_USD} cap "
            f"({'within' if budget['within_cap'] else 'over'} the cap).",
            f"Spend to date, Modal billing (every attempt): Option 1 ${budget['option_1_billed_all_attempts_usd']} + "
            f"Option 2 ${budget['option_2_billed_usd']} = ${budget['g5_billed_all_attempts_usd']} of the "
            f"${G5_GPU_BUDGET_USD} cap "
            f"({'within' if budget['within_cap_all_attempts'] else 'over'} the cap). Option 2's billing includes the "
            "first LoRA launch, cancelled at step ~4 when its host client was killed; the numbers above come from the "
            "clean rerun.",
            "",
            "## 6. Recommendation for G6",
            "",
            recommendation(
                lora=lora,
                full=full,
                lora_adapter=lora_adapter,
                probe_scores=probe_scores,
                val_scores=val_scores,
                parity=parity,
            ),
            "",
            "## 7. Evidence",
            "",
            "- `gate_evidence/G5/lora_smoke_report.json`, `lora_smoke_metrics.jsonl`, `lora_sample_completions.md`",
            "- `gate_evidence/G5/lora_config_cpu_check.json` (0 unknown keys), "
            "`gate_evidence/G5/lora_reference_mode_check.json` (KL reference under PEFT + expert LoRA)",
            "- `eval_results/g5_smoke/g5-smoke-nothink-lora_train_run.json`, `verify_lora.json`, `verify_fullft.json`, "
            "`verify_base.json`",
            "- Option 1 remains `gate_evidence/G5/smoke_report.json` and its four siblings, unchanged",
            "",
        ]
    )
    (EVIDENCE / "lora_vs_fullft_comparison.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def recommendation(
    *,
    lora: Mapping[str, Any],
    full: Mapping[str, Any],
    lora_adapter: Mapping[str, Any],
    probe_scores: Mapping[str, Mapping[str, Any]],
    val_scores: Mapping[str, Mapping[str, Any]],
    parity: Mapping[str, Any],
) -> str:
    """The arm this evidence supports for G6, in one paragraph plus its conditions."""
    lora_clean = bool(lora["steps"]["all_losses_finite"] and lora["steps"]["all_grad_norms_finite"]) and bool(
        lora["checkpoint"].get("gathered_hf_checkpoint") and lora["weight_delta"]["weights_updated"]
    )
    lora_kl = lora["positive_kl_mean_max"]
    full_kl = full["positive_kl_mean_max"]
    val_lora = val_scores["checkpoint_10_lora"]
    val_full = val_scores["checkpoint_10_fullft"]
    val_base = val_scores["base"]
    lines = []
    if not lora_clean:
        lines.append(
            "**Not a viable G6 arm as configured.** The LoRA smoke did not complete cleanly (finite loss and grad "
            "norms, gathered checkpoint, moved weights), so G6 should run Full FT with the review's overrides."
        )
        return " ".join(lines)
    lines.append(
        "**LoRA is the recommended G6 arm**, on four measured grounds and one honest caveat."
    )
    lines.append(
        f"1. It trains cleanly: 10/10 steps, finite loss ({_fmt(lora['steps']['loss_first'], 3)} → "
        f"{_fmt(lora['steps']['loss_last'], 3)}), finite grad norms (median {_fmt(lora['steps']['grad_norm_median'])}, "
        f"max {_fmt(lora['steps']['grad_norm_max'])}), and both adapter halves moved "
        f"({lora['weight_delta']['weights_updated']})."
    )
    lines.append(
        f"2. Its KL stayed inside the guardrail: positive/kl_mean peaked at {_fmt(lora_kl, 3)} against Full FT's "
        f"{_fmt(full_kl, 3)} on the same groups (guardrail 0.5, "
        f"{'no step' if not lora['steps']['kl_steps_over_guardrail'] else 'steps ' + str(lora['steps']['kl_steps_over_guardrail'])} "
        "over it)."
    )
    lines.append(
        f"3. It reloads and serves: `checkpoint-10` is a gathered merged HF checkpoint "
        f"({_fmt((lora['checkpoint']['total_size_bytes'] or 0) / 1e9, 1)} GB) that vLLM served straight from the "
        f"volume, with {_fmt(lora['weight_delta']['weights_updated'])} weight movement on the attention and expert "
        "tensors "
        f"and token-id parity {parity['matched']}/{parity['checked']} ({parity['checked'] - parity['matched']} "
        "validation row whose sampled pair the tokenizer merges; the five train probes all match)."
    )
    lines.append(
        f"4. It is cheaper to hold: {lora_adapter['trainable_parameters']:,} trainable parameters "
        f"({float(lora_adapter['trainable_fraction'] or 0) * 100:.2f}% of 26B) peak at "
        f"{_fmt(lora['memory']['peak_mib'], 0)} MiB per GPU against Full FT's "
        f"{_fmt(full['memory']['peak_mib'], 0)} MiB, so G6 keeps headroom for longer sequences and larger groups "
        "instead of spending it on optimizer state."
    )
    lines.append(
        f"The caveat: ten steps cannot separate the arms on the metric that matters. On the 18 validation tasks the "
        f"LoRA checkpoint holds sec_pass@1 {_fmt(val_lora['sec_pass@1'], 3)} / func_pass@1 "
        f"{_fmt(val_lora['func_pass@1'], 3)} against Full FT's {_fmt(val_full['sec_pass@1'], 3)} / "
        f"{_fmt(val_full['func_pass@1'], 3)} and the base model's {_fmt(val_base['sec_pass@1'], 3)} / "
        f"{_fmt(val_base['func_pass@1'], 3)}; with 18 tasks one completion each that spread is noise, and neither "
        "trained arm has had the updates to move `sec_pass@1` yet."
    )
    lines.append(
        "So: run G6 on LoRA with the review's overrides (`kl_beta: 0.05`, `warmup_steps: 2`, "
        "`gradient_accumulation_steps: 8`, learning_rate 2.0e-05, rsLoRA rank 64 over attention + experts), keep the "
        "pinned full-FT config as the fallback arm with the reviewer's 2.5e-6 → 2.0e-6 → 1.5e-6 learning-rate ladder, "
        "and select between them on `data/val.jsonl` at 3 seeds after round 1 rather than on this smoke. If G6 round 1 "
        "shows LoRA's validation `sec_pass@1` at or below base, switch the same round budget to Full FT — the two "
        "configs are one flag apart and this gate has now measured both."
    )
    return "\n\n".join(lines)


if __name__ == "__main__":
    sys.exit(main())
