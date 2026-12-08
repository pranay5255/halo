"""Assemble G5's evidence from the two Modal runs: metrics, probe grading, the review packet's numbers.

Everything here is host-side and free: it reads the raw reports the Modal functions returned, grades the five
``checkpoint-10`` probe completions with the local Foundry grader, and writes the three evidence files the G5 review
reads.

    uv run python scripts/g5_smoke_report.py

Output:

- ``gate_evidence/G5/smoke_metrics.jsonl``: one line per optimizer step (loss, grad norm, learning rate, KL, step
  seconds, finiteness);
- ``gate_evidence/G5/smoke_probes.json``: the full per-probe grading rows for base and ``checkpoint-10``;
- ``gate_evidence/G5/sample_completions.md``: the five inspected prompts, base against ``checkpoint-10``, with both
  arms graded by the same local grader;
- ``gate_evidence/G5/smoke_report.json``: the run's commands, config hash, dataset statistics, step audit,
  weight-update proof, vLLM reload result, exact G5 spend and the projected G6 cost and wall clock.

The base arm is re-graded here rather than read from the G4 checkpoint files, so both sides of the comparison come
from one grader and one run; the recorded G4 grade is carried alongside as the agreement check.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
from pathlib import Path
import statistics
import sys
import time
from typing import Any, Mapping, Sequence

if __package__:
    from . import foundry_grader as foundry
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import foundry_grader as foundry
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
SMOKE_DIR = ROOT / "eval_results" / "g5_smoke"
EVIDENCE = ROOT / "gate_evidence" / "G5"
PILOT_DIR = ROOT / "eval_results" / "g4_pilot"
TRAIN_REPORT = SMOKE_DIR / "g5-smoke-nothink_train_run.json"
VERIFY_REPORT = SMOKE_DIR / "verify_checkpoint_vllm_raw.json"
TRAIN_LOG = SMOKE_DIR / "g5-smoke-nothink.log"
CURRICULUM = EVIDENCE / "smoke_curriculum_manifest.json"
TEMPLATE_PARITY = EVIDENCE / "template_parity_thinking_off_20.json"
SMOKE_DATASET = ROOT / "data" / "offline_grpo_smoke.jsonl"
PILOT_TASKS = PILOT_DIR / "pilot_tasks_24.jsonl"
PILOT_RAW = PILOT_DIR / "pilot_thinking_off_raw.jsonl"
PILOT_GRADED = PILOT_DIR / "graded_thinking_off.jsonl"
G4_PILOT_RUN = PILOT_DIR / "pilot_ab_run.json"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
TOKENIZER = (
    Path.home()
    / ".cache"
    / "huggingface"
    / "hub"
    / "models--google--gemma-4-26B-A4B-it"
    / "snapshots"
    / "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
    / "tokenizer.json"
)
USD_PER_GPU_SECOND = 0.001386
H200_4_USD_PER_SECOND = 4 * USD_PER_GPU_SECOND
G5_GPU_BUDGET_USD = 12.0
G6_ROUNDS = 3
G6_TRAIN_STEPS_PER_ROUND = 60
G6_VAL_SEEDS = 3

METRIC_KEYS = ("loss", "grad_norm", "learning_rate", "epoch", "step")
PILOT_TEMPERATURE = 1.0
PILOT_TOP_P = 0.95
PILOT_CONCURRENCY = 16


def load_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        raise SystemExit(f"missing {path}; run the Modal entrypoints first")
    return json.loads(path.read_text(encoding="utf-8"))


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def finite(value: Any) -> bool:
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def step_rows(run: Mapping[str, Any]) -> list[dict[str, Any]]:
    """One record per optimizer step, with the wall time each step took."""
    metrics = run.get("metrics") or []
    rows: list[dict[str, Any]] = []
    previous = 0.0
    for index, entry in enumerate(metrics, start=1):
        elapsed = entry.get("seconds")
        row: dict[str, Any] = {
            "step": int(entry["step"]) if isinstance(entry.get("step"), (int, float)) else index,
            "loss": entry.get("loss"),
            "grad_norm": entry.get("grad_norm"),
            "learning_rate": entry.get("learning_rate"),
            "epoch": entry.get("epoch"),
            "step_seconds": round(float(elapsed) - previous, 2) if isinstance(elapsed, (int, float)) else None,
        }
        for key, value in entry.items():
            if key == "kl" or key.endswith("/kl") or key.endswith("_kl") or "kl_" in key or key.startswith("kl_"):
                if finite(value):
                    row[key] = value
        row["loss_finite"] = finite(row["loss"])
        row["grad_norm_finite"] = finite(row["grad_norm"])
        rows.append(row)
        if isinstance(elapsed, (int, float)):
            previous = float(elapsed)
    return rows


def summarise_steps(rows: Sequence[Mapping[str, Any]], *, expected: int) -> dict[str, Any]:
    losses = [row["loss"] for row in rows if finite(row.get("loss"))]
    norms = [row["grad_norm"] for row in rows if finite(row.get("grad_norm"))]
    durations = [row["step_seconds"] for row in rows if finite(row.get("step_seconds"))]
    kl_keys = sorted({key for row in rows for key in row if "kl" in key.lower()})
    kl_means = [row[key] for key in kl_keys if key.endswith("kl_mean") for row in rows if key in row]
    kl_components = [row[key] for key in kl_keys for row in rows if key in row]
    return {
        "steps_logged": len(rows),
        "expected_steps": expected,
        "all_steps_logged": len(rows) >= expected,
        "all_losses_finite": len(losses) == len(rows) and bool(rows),
        "all_grad_norms_finite": len(norms) == len(rows) and bool(rows),
        "loss_first": round(losses[0], 6) if losses else None,
        "loss_last": round(losses[-1], 6) if losses else None,
        "loss_min": round(min(losses), 6) if losses else None,
        "loss_max": round(max(losses), 6) if losses else None,
        "grad_norm_max": round(max(norms), 6) if norms else None,
        "grad_norm_median": round(statistics.median(norms), 6) if norms else None,
        "step_seconds_median": round(statistics.median(durations), 2) if durations else None,
        "step_seconds_max": round(max(durations), 2) if durations else None,
        "kl_keys": kl_keys,
        "kl_values": {
            key: [row[key] for row in rows if key in row][-3:] for key in kl_keys
        },
        # The no-go blocker is a KL explosion (> 0.5). The guardrail is read on the per-step mean KL, which is the
        # quantity the k3 term adds; the per-row components inside a step are recorded separately. Every step over
        # the guardrail is listed by number: a trend and a single excursion are different findings.
        "kl_mean_max": round(max(kl_means), 6) if kl_means else None,
        "kl_component_max": round(max(kl_components), 6) if kl_components else None,
        "kl_mean_series": [
            {"step": row["step"], "key": key, "value": row[key]}
            for row in rows
            for key in kl_keys
            if key.endswith("kl_mean") and key in row
        ],
        "kl_guardrail": 0.5,
        "kl_steps_over_guardrail": sorted(
            {
                row["step"]
                for row in rows
                for key in kl_keys
                if key.endswith("kl_mean") and row.get(key, 0.0) > 0.5
            }
        ),
        "kl_within_bounds": (max(kl_means) <= 0.5) if kl_means else None,
    }


def grade(completions: Sequence[Mapping[str, Any]], tasks: Mapping[str, Mapping[str, Any]], *, workers: int) -> list[dict[str, Any]]:
    """Grade one completion per prompt with the local Foundry grader (functional and security suites)."""

    def run(job: Mapping[str, Any]) -> dict[str, Any]:
        task = tasks[job["task_id"]]
        began = time.monotonic()
        grade_row = foundry.grade_submission(
            job["content"],
            task=ROOT / task["task_path"],
            contract_name=task["contract_name"],
            forge=FORGE,
            solc=SOLC,
        )
        return {
            "task_id": job["task_id"],
            "stratum": job.get("stratum"),
            "humans_seconds": round(time.monotonic() - began, 2),
            **grade_row,
        }

    with ThreadPoolExecutor(max_workers=workers) as pool:
        return list(pool.map(run, completions))


def code_blocks(content: str) -> int:
    """How many ``<CODE>…</CODE>`` blocks the answer holds (one is the contract; more is a repeated attempt)."""
    return min(content.count("<CODE>"), content.count("</CODE>"))


def has_code_block(content: str) -> bool:
    return code_blocks(content) >= 1


def probe_parity(rows: Sequence[Mapping[str, Any]], prompts: Mapping[str, Sequence[Mapping[str, Any]]]) -> dict[str, Any]:
    """The trained checkpoint's served prompt against the trainer render, on the engine's own token ids."""
    from tokenizers import Tokenizer

    tokenizer = Tokenizer.from_file(str(TOKENIZER))
    mode = runtime.resolve_mode(runtime.THINKING_OFF)
    checks: list[dict[str, Any]] = []
    for row in rows:
        if row.get("error") or not row.get("token_ids"):
            checks.append({"task_id": row.get("task_id"), "matched": False, "reason": "no engine token ids"})
            continue
        truncated = row.get("finish_reason") == "length"
        content, reasoning = runtime.boundary_faithful_completion(
            mode=mode,
            content=row.get("content") or "",
            reasoning_content=row.get("reasoning_content") or "",
            sampled_text=runtime.sampled_text(row),
            truncated=truncated,
        )
        parity = runtime.assert_row_parity(
            mode, prompts[row["task_id"]], content, reasoning, sampled_text=runtime.sampled_text(row),
            truncated=truncated,
        )
        rendered = tokenizer.encode(
            runtime.render_conversation(
                mode, [*prompts[row["task_id"]], mode.completion_message(content, reasoning)],
                add_generation_prompt=False,
            ),
            add_special_tokens=False,
        ).ids
        expected = list(row.get("prompt_token_ids") or []) + list(row["token_ids"])
        compared = rendered[:-1] if truncated and ownership_stop(row) else rendered
        checks.append(
            {
                "task_id": row["task_id"],
                "render_exact": parity["render_exact"],
                "truncated": truncated,
                "stop_token_rendered": parity["stop_token_rendered"],
                "rendered_tokens": len(rendered),
                "engine_tokens": len(expected),
                "matched": compared == expected,
            }
        )
    return {
        "method": (
            "each checkpoint-10 completion is re-rendered with the pinned thinking_off template and re-encoded with the "
            "pinned Gemma 4 tokenizer; the ids must equal the engine's own prompt_token_ids + token_ids"
        ),
        "checked": len(checks),
        "matched": sum(1 for check in checks if check.get("matched")),
        "all_matched": bool(checks) and all(check.get("matched") for check in checks),
        "checks": checks,
    }


def ownership_stop(row: Mapping[str, Any]) -> bool:
    """True when the sampled text does not already carry the stop token a truncated render adds."""
    sampled = runtime.sampled_text(row) or ""
    return not sampled.endswith(runtime.TURN_END)


def prompt_length_pressure() -> dict[str, Any]:
    """How the 17 smoke rows sit against ``max_prompt_length: 2560``."""
    from tokenizers import Tokenizer

    tokenizer = Tokenizer.from_file(str(TOKENIZER))
    mode = runtime.resolve_mode(runtime.THINKING_OFF)
    settings = runtime.load_raw()
    cap = int(settings["modes"][runtime.THINKING_OFF]["max_prompt_length"])
    lengths = []
    for row in load_jsonl(SMOKE_DATASET):
        rendered = runtime.render_conversation(mode, row["prompt"], add_generation_prompt=True)
        lengths.append(len(tokenizer.encode(rendered, add_special_tokens=False).ids))
    return {
        "cap": cap,
        "rows": len(lengths),
        "max": max(lengths),
        "median": int(statistics.median(lengths)),
        "rows_over_cap": sum(1 for length in lengths if length > cap),
        "note": (
            "a prompt over the cap is truncated to its last 2560 tokens by the pinned config, exactly as the G4 "
            "config does; this is a length budget, not a parity failure"
        ),
    }


def g6_projection(
    *,
    train_report: Mapping[str, Any],
    verify_report: Mapping[str, Any],
    steps: Mapping[str, Any],
    cpu_scoring_seconds_per_completion: float,
) -> dict[str, Any]:
    """G6's cost and wall clock from this smoke's measured step time and the G4 pilot's measured throughput."""
    pilot = load_json(G4_PILOT_RUN)
    generation_seconds = float(pilot["steps"]["generation"]["seconds"])
    pilot_completions = int(pilot["capture"]["per_mode"]["off"]["completions"] + pilot["capture"]["per_mode"]["on_4096"]["completions"])
    startup_seconds = float(pilot["steps"]["server"]["startup_seconds"])
    seconds_per_completion = generation_seconds / pilot_completions
    train_completions = len(load_jsonl(ROOT / "data" / "train.jsonl"))
    val_completions = len(load_jsonl(ROOT / "data" / "val.jsonl"))
    completions_per_round = train_completions * 8
    step_seconds = steps.get("step_seconds_median") or 60.0
    overhead_seconds = float(train_report.get("run", {}).get("wall_clock_seconds") or 0) - float(
        steps.get("step_seconds_median") or 0
    ) * float(steps.get("steps_logged") or 0)
    overhead_seconds = max(overhead_seconds, 0.0)
    rollout_seconds = startup_seconds + completions_per_round * seconds_per_completion
    scoring_seconds = completions_per_round * cpu_scoring_seconds_per_completion
    training_seconds = overhead_seconds + G6_TRAIN_STEPS_PER_ROUND * step_seconds
    val_seconds = (
        startup_seconds + val_completions * G6_VAL_SEEDS * seconds_per_completion
    )
    rounds = G6_ROUNDS
    rollout_usd = rollout_seconds * USD_PER_GPU_SECOND
    training_usd = training_seconds * H200_4_USD_PER_SECOND
    val_usd = val_seconds * USD_PER_GPU_SECOND
    total_usd = rounds * (rollout_usd + training_usd + val_usd)
    total_hours = rounds * (rollout_seconds + scoring_seconds + training_seconds + val_seconds) / 3600
    g5_usd = float(train_report.get("est_usd") or 0.0) + float(verify_report.get("est_usd") or 0.0)
    return {
        "measured_constants": {
            "seconds_per_completion": {
                "value": round(seconds_per_completion, 4),
                "source": (
                    f"G4 pilot: {pilot_completions} completions in {generation_seconds}s at concurrency "
                    f"{PILOT_CONCURRENCY} (temperature {PILOT_TEMPERATURE}, top_p {PILOT_TOP_P})"
                ),
            },
            "server_startup_seconds": {"value": round(startup_seconds, 1), "source": "G4 pilot vLLM startup"},
            "train_step_seconds": {
                "value": round(step_seconds, 2),
                "source": "G5 smoke median optimizer step on H200:4 (this run)",
            },
            "train_fixed_overhead_seconds": {
                "value": round(overhead_seconds, 1),
                "source": "G5 smoke wall clock minus its measured step time: model load, KL reference sweep, save",
            },
            "cpu_scoring_seconds_per_completion": {
                "value": round(cpu_scoring_seconds_per_completion, 2),
                "source": "G5 probe grading with the local Foundry grader (this run), one completion per worker",
            },
        },
        "per_round": {
            "rollout": {
                "completions": completions_per_round,
                "prompts": train_completions,
                "generations_per_prompt": 8,
                "seconds": round(rollout_seconds, 1),
                "usd": round(rollout_usd, 4),
            },
            "cpu_scoring": {
                "completions": completions_per_round,
                "seconds": round(scoring_seconds, 1),
                "usd": 0.0,
                "whitecircle_events": completions_per_round,
            },
            "training": {
                "steps": G6_TRAIN_STEPS_PER_ROUND,
                "seconds": round(training_seconds, 1),
                "usd": round(training_usd, 4),
            },
            "validation": {
                "prompts": val_completions,
                "seeds": G6_VAL_SEEDS,
                "completions": val_completions * G6_VAL_SEEDS,
                "seconds": round(val_seconds, 1),
                "usd": round(val_usd, 4),
            },
        },
        "rounds": rounds,
        "total": {
            "gpu_usd": round(rounds * (rollout_usd + training_usd + val_usd), 2),
            "wall_clock_hours": round(total_hours, 2),
            "wall_clock_hours_gpu_only": round(rounds * (rollout_seconds + training_seconds + val_seconds) / 3600, 2),
            "whitecircle_events": rounds * completions_per_round,
        },
        "g5_spend_usd": round(g5_usd, 4),
        "budget": {
            "g5_cap_usd": G5_GPU_BUDGET_USD,
            "g5_within_cap": g5_usd <= G5_GPU_BUDGET_USD,
            "g6_projected_usd": round(rounds * (rollout_usd + training_usd + val_usd), 2),
        },
        "notes": [
            "rollout concurrency is the G4 pilot's 16 requests; raising --max-num-seqs/concurrency moves throughput up, and the projection only uses measured numbers",
            "CPU scoring runs on the host at $0 GPU; its wall clock is real time but not Modal spend",
            "White Circle events are counted, not priced: the allowance comes from the G0 workspace record",
            "checkpoint selection evaluates data/val.jsonl only; held-out stays untouched until G7",
        ],
    }


def probe_rows_of(
    verify_report: Mapping[str, Any],
    base_graded: Mapping[tuple[str, int], Mapping[str, Any]],
    base_rewards: Mapping[tuple[str, int], Mapping[str, Any]],
) -> list[dict[str, Any]]:
    """The five probes with the base arm's own record on each, from the verify report or its strata map."""
    entries = verify_report.get("probes") or []
    strata = verify_report.get("strata") or {}
    rows: list[dict[str, Any]] = []
    for entry in entries:
        if isinstance(entry, str):
            task_id, recorded = entry, {}
        else:
            task_id, recorded = entry["task_id"], dict(entry)
        task_id = str(task_id)
        graded = [base_graded.get((task_id, index), {}) for index in range(8)]
        rewards = [
            float(base_rewards[(task_id, index)]["reward"])
            for index in range(8)
            if (task_id, index) in base_rewards
        ]
        rows.append(
            {
                "task_id": task_id,
                "stratum": recorded.get("stratum") or strata.get(task_id) or "",
                "archetype": recorded.get("archetype"),
                "base_reward_mean": recorded.get("base_reward_mean")
                if recorded.get("base_reward_mean") is not None
                else (round(statistics.fmean(rewards), 6) if rewards else None),
                "base_sec_pass_of_8": recorded.get("base_sec_pass_of_8")
                if recorded.get("base_sec_pass_of_8") is not None
                else sum(1 for row in graded if row.get("sec_pass")),
                "base_func_pass_of_8": recorded.get("base_func_pass_of_8")
                if recorded.get("base_func_pass_of_8") is not None
                else sum(1 for row in graded if row.get("func_pass")),
                "base_compile_ok_of_8": recorded.get("base_compile_ok_of_8")
                if recorded.get("base_compile_ok_of_8") is not None
                else sum(1 for row in graded if row.get("compile_ok")),
                "base_rewards_recorded": rewards,
            }
        )
    return rows


def markdown_table(rows: Sequence[Mapping[str, Any]], columns: Sequence[str]) -> str:
    header = "| " + " | ".join(columns) + " |"
    divider = "| " + " | ".join("---" for _ in columns) + " |"
    body = ["| " + " | ".join(str(row.get(column, "")) for column in columns) + " |" for row in rows]
    return "\n".join([header, divider, *body])


def write_sample_completions(
    *,
    probes: Sequence[Mapping[str, Any]],
    base: Sequence[Mapping[str, Any]],
    trained: Sequence[Mapping[str, Any]],
    base_raw: Mapping[str, Mapping[str, Any]],
    base_recorded: Mapping[str, Mapping[str, Any]],
    trained_raw: Mapping[str, Mapping[str, Any]],
    path: Path,
) -> None:
    lines = [
        "# G5 sample completions: base vs `checkpoint-10` on five stratified pilot prompts",
        "",
        "Both arms were graded by the same local grader (`scripts/foundry_grader.py`, solc 0.8.24, offline Foundry) "
        "on the same frozen task package. The base arm is `google/gemma-4-26B-A4B-it` @ "
        "`4d7ae498…` sampled at the G4 pilot's seed; the trained arm is `checkpoint-10` served by "
        "`public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` at `temperature=0.6, top_p=0.95, seed=0`, the frozen "
        "evaluation settings.",
        "",
        "A single completion per prompt is an inspection artifact, not a metric: G5's job is to prove the checkpoint "
        "reloads and still writes real Solidity. Held-out measurement is G7.",
        "",
        markdown_table(
            [
                {
                    "prompt": probe["task_id"],
                    "stratum": probe["stratum"],
                    "base (8 samples) sec/func/compile": f"{probe.get('base_sec_pass_of_8')}/"
                    f"{probe.get('base_func_pass_of_8')}/{probe.get('base_compile_ok_of_8')}",
                    "base sample grade": grade_cell(base_cell),
                    "checkpoint-10": grade_cell(trained_cell),
                }
                for probe, base_cell, trained_cell in zip(probes, base, trained)
            ],
            ["prompt", "stratum", "base (8 samples) sec/func/compile", "base sample grade", "checkpoint-10"],
        ),
        "",
        "`compile / abi / func / sec` is reported per arm below, with the grader's own reason codes.",
        "",
    ]
    for probe, base_cell, trained_cell in zip(probes, base, trained):
        base_row = base_raw.get(probe["task_id"], {})
        recorded_row = base_recorded.get(probe["task_id"], {})
        trained_row = trained_raw.get(probe["task_id"], {})
        lines.extend(
            [
                f"## {probe['task_id']} — {probe['stratum']}",
                "",
                f"- Base arm, recorded G4 sample #0: compile={recorded_row.get('compile_ok')} "
                f"func={recorded_row.get('func_pass')} sec={recorded_row.get('sec_pass')} "
                f"outcome={recorded_row.get('outcome')}; the 8 pilot samples mean reward "
                f"{probe.get('base_reward_mean')} and scored sec {probe.get('base_sec_pass_of_8')}/8, "
                f"func {probe.get('base_func_pass_of_8')}/8, compile {probe.get('base_compile_ok_of_8')}/8",
                f"- Base arm, re-graded here: {grade_line(base_cell)}",
                f"- `checkpoint-10`: {grade_line(trained_cell)}",
                "",
                "<details><summary>base completion (first 60 lines)</summary>",
                "",
                "```solidity",
                excerpt(base_row.get("content") or ""),
                "```",
                "",
                "</details>",
                "",
                "<details><summary>checkpoint-10 completion (first 60 lines)</summary>",
                "",
                "```solidity",
                excerpt(trained_row.get("content") or ""),
                "```",
                "",
                "</details>",
                "",
            ]
        )
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")


def excerpt(content: str, lines: int = 60) -> str:
    body = content.strip().splitlines()
    return "\n".join(body[:lines]) + ("\n…" if len(body) > lines else "")


def grade_cell(row: Mapping[str, Any]) -> str:
    return (
        f"{'C' if row.get('compile_ok') else '–'}"
        f"{'A' if row.get('abi_ok') else '–'}"
        f"{'F' if row.get('func_pass') else '–'}"
        f"{'S' if row.get('sec_pass') else '–'}"
    )


def grade_line(row: Mapping[str, Any]) -> str:
    return (
        f"compile={row.get('compile_ok')} abi={row.get('abi_ok')} func={row.get('func_pass')} "
        f"sec={row.get('sec_pass')} codes={row.get('reason_codes')} runtime={row.get('runtime_ms')}ms"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--train-report", type=Path, default=TRAIN_REPORT)
    parser.add_argument("--verify-report", type=Path, default=VERIFY_REPORT)
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args(argv)

    for tool in (FORGE, SOLC):
        if not tool.is_file():
            raise SystemExit(f"missing local toolchain binary {tool}")

    train_report = load_json(args.train_report)
    verify_report = load_json(args.verify_report)
    curriculum = load_json(CURRICULUM)
    parity = load_json(TEMPLATE_PARITY)
    tasks = {row["task_id"]: row for row in load_jsonl(PILOT_TASKS)}
    base_raw = {
        (row["task_id"], int(row["index"])): row for row in load_jsonl(PILOT_RAW)
    }
    base_graded = {
        (row["task_id"], int(row["index"])): row for row in load_jsonl(PILOT_GRADED)
    }

    rows = step_rows(train_report.get("run") or {})
    metrics_path = EVIDENCE / "smoke_metrics.jsonl"
    metrics_path.write_text(
        "".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8"
    )
    expected_steps = int(curriculum["training_geometry"]["rows_per_optimizer_step"] and 10)
    steps = summarise_steps(rows, expected=expected_steps)

    base_rewards = {
        (row["task_id"], int(row["index"])): row for row in load_jsonl(PILOT_DIR / "reward_thinking_off.jsonl")
    }
    probes = probe_rows_of(verify_report, base_graded, base_rewards)
    trained_raw = {row["task_id"]: row for row in verify_report.get("rows") or []}
    if len(probes) != 5:
        raise SystemExit(f"the verify report carries {len(probes)} probes, expected 5")

    trained_jobs = [
        {"task_id": probe["task_id"], "stratum": probe["stratum"], "content": trained_raw[probe["task_id"]]["content"]}
        for probe in probes
    ]
    base_jobs = [
        {"task_id": probe["task_id"], "stratum": probe["stratum"], "content": base_raw[(probe["task_id"], 0)]["content"]}
        for probe in probes
    ]
    started = time.monotonic()
    trained_grades = grade(trained_jobs, tasks, workers=args.workers)
    base_grades = grade(base_jobs, tasks, workers=args.workers)
    grading_seconds = time.monotonic() - started
    cpu_per_completion = grading_seconds / (len(trained_grades) + len(base_grades))

    def agreement(grades: Sequence[Mapping[str, Any]], key: str = "sec_pass") -> dict[str, Any]:
        matching = sum(
            1
            for row in grades
            if bool(row.get(key)) == bool(base_graded[(row["task_id"], 0)].get(key))
        )
        return {"field": key, "agree": matching, "of": len(grades)}

    probe_rows = []
    for probe, base_cell, trained_cell in zip(probes, base_grades, trained_grades):
        task_id = probe["task_id"]
        probe_rows.append(
            {
                "task_id": task_id,
                "stratum": verify_report.get("strata", {}).get(task_id),
                "base_recorded": {
                    key: base_graded[(task_id, 0)].get(key)
                    for key in ("compile_ok", "abi_ok", "func_pass", "sec_pass", "outcome", "failure")
                },
                "base_regraded": base_cell,
                "checkpoint10": trained_cell,
                "checkpoint10_code_blocks": code_blocks(trained_raw[task_id]["content"]),
                "checkpoint10_valid_code_block": code_blocks(trained_raw[task_id]["content"]) == 1,
                "checkpoint10_truncated": trained_raw[task_id].get("finish_reason") == "length",
                "checkpoint10_finish_reason": trained_raw[task_id].get("finish_reason"),
                "checkpoint10_completion_tokens": (trained_raw[task_id].get("usage") or {}).get("completion_tokens"),
                "checkpoint10_seconds": trained_raw[task_id].get("seconds"),
            }
        )

    def tally(key: str) -> dict[str, Any]:
        base_count = sum(1 for row in base_grades if row.get(key))
        trained_count = sum(1 for row in trained_grades if row.get(key))
        return {"base": base_count, "checkpoint10": trained_count, "of": len(probes)}

    valid_blocks = sum(1 for row in trained_raw.values() if code_blocks(row.get("content") or "") == 1)
    solvable_blocks = sum(1 for row in trained_raw.values() if has_code_block(row.get("content") or ""))
    truncated_rows = sum(1 for row in trained_raw.values() if row.get("finish_reason") == "length")
    request_errors = sum(1 for row in trained_raw.values() if row.get("error"))
    checkpoint = train_report.get("checkpoint") or {}
    weight_delta = (checkpoint.get("weight_delta") or {})
    projection = g6_projection(
        train_report=train_report,
        verify_report=verify_report,
        steps=steps,
        cpu_scoring_seconds_per_completion=cpu_per_completion,
    )
    prompt_pressure = prompt_length_pressure()
    trained_parity = probe_parity(
        [trained_raw[probe["task_id"]] for probe in probes],
        {row["task_id"]: row["prompt"] for row in load_jsonl(PILOT_TASKS)},
    )

    report = {
        "schema_version": "solbaxbench.g5_smoke_report.v1",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gate": "G5",
        "task_ids": ["T5.1", "T5.2"],
        "decision_options": "Option 1B — iterative Offline GRPO on Modal, mode thinking_off",
        "model": {"hf_id": "google/gemma-4-26B-A4B-it", "revision": "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"},
        "training": {
            "image": train_report.get("image"),
            "gpu": train_report.get("gpu"),
            "command": train_report.get("command"),
            "config": {
                "pinned_path": "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml",
                "pinned_sha256": sha256_file(ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"),
                "runtime_path": (train_report.get("runtime_config") or {}).get("path"),
                "runtime_sha256": (train_report.get("runtime_config") or {}).get("sha256"),
                "overrides": (train_report.get("runtime_config") or {}).get("overrides"),
                "effective_text": (train_report.get("runtime_config") or {}).get("text"),
            },
            "dataset": train_report.get("dataset"),
            "status": train_report.get("status"),
            "exit_code": (train_report.get("run") or {}).get("exit_code"),
            "timed_out": (train_report.get("run") or {}).get("timed_out"),
            "wall_clock_seconds": (train_report.get("run") or {}).get("wall_clock_seconds"),
            "log": {
                "path": (train_report.get("run") or {}).get("log_path"),
                "lines": (train_report.get("run") or {}).get("log_lines"),
            },
            "peak_gpu_memory": (train_report.get("run") or {}).get("memory"),
            "steps": steps,
        },
        "dataset_audit": {
            "path": curriculum["dataset"]["path"],
            "sha256": curriculum["dataset"]["sha256"],
            "rows": curriculum["dataset"]["rows"],
            "completions": curriculum["dataset"]["completions"],
            "rewards_min": curriculum["dataset"]["rewards_min"],
            "rewards_max": curriculum["dataset"]["rewards_max"],
            "rewards_mean": curriculum["dataset"]["rewards_mean"],
            "wc_scored_rate": curriculum["wc_scored_rate"],
            "wc_scored": curriculum["wc_scored"],
            "wc_scored_of": curriculum["wc_scored_of"],
            "bucket_counts": curriculum["bucket_counts"],
            "groups_total": curriculum["groups_total"],
            "groups_included": curriculum["groups_included"],
            "post_filter_groups": curriculum["post_filter_groups"],
            "post_filter_completions": curriculum["post_filter_completions"],
            "pre_filter_degenerate_group_frac": curriculum["pre_filter_degenerate_group_frac"],
            "wc_degenerate_group_frac": curriculum["wc_degenerate_group_frac"],
            "completions_dropped_harness": curriculum["completions_dropped_harness"],
            "dropped_harness_noise": curriculum["dropped_harness_noise"],
            "firewall": curriculum["firewall"],
            "assert_row_parity": curriculum["assert_row_parity"],
            "tokenizer_parity": {
                key: value for key, value in curriculum["tokenizer_parity"].items() if key != "entries"
            },
            "training_geometry": curriculum["training_geometry"],
            "prompt_length_pressure": prompt_pressure,
        },
        "template_parity": {
            "locked_mode_samples": {
                "path": str(TEMPLATE_PARITY.relative_to(ROOT)),
                "sha256": sha256_file(TEMPLATE_PARITY),
                "passed": parity.get("passed"),
                "checks": parity.get("checks"),
                "samples": parity.get("samples"),
                "modes": parity.get("modes"),
            },
            "checkpoint_served_template": trained_parity,
        },
        "checkpoint": {
            "latest": checkpoint.get("latest"),
            "files": checkpoint.get("files"),
            "gathered_hf_checkpoint": checkpoint.get("gathered_hf_checkpoint"),
            "tensor_count": checkpoint.get("tensor_count"),
            "total_size_bytes": checkpoint.get("total_size_bytes"),
            "weight_delta": {
                "compared": weight_delta.get("compared"),
                "weights_updated": weight_delta.get("weights_updated"),
                "tensors": weight_delta.get("tensors"),
                "base_revision": weight_delta.get("base_revision"),
            },
        },
        "reload": {
            "checkpoint": verify_report.get("checkpoint"),
            "served_model_name": verify_report.get("served_model_name"),
            "status": verify_report.get("status"),
            "server": (verify_report.get("steps") or {}).get("server"),
            "generation_seconds": (verify_report.get("steps") or {}).get("generation", {}).get("seconds"),
            "gpu_seconds": verify_report.get("gpu_seconds"),
            "rows": len(verify_report.get("rows") or []),
            "answers_with_solidity": solvable_blocks,
            "exactly_one_code_block": valid_blocks,
            "truncated_at_max_tokens": truncated_rows,
            "request_errors": request_errors,
            "reload_ok": (
                verify_report.get("status") == "completed"
                and request_errors == 0
                and solvable_blocks == len(probes)
            ),
            "foundry": {
                "compile_ok": tally("compile_ok"),
                "abi_ok": tally("abi_ok"),
                "func_pass": tally("func_pass"),
                "sec_pass": tally("sec_pass"),
                "base_regrade_agrees_with_recorded": agreement(base_grades),
            },
            "probes": probe_rows,
            "sampling": {
                "temperature": 0.6,
                "top_p": 0.95,
                "seed": 0,
                "max_tokens": 6144,
                "chat_template_kwargs": {"enable_thinking": False},
            },
        },
        "steps_audit": steps,
        "cost": {
            "billing_note": (
                "g5_total_usd is the two clean runs this report is built from. Modal's own billing report for the "
                "workspace lists every offline-grpo app of this gate, failed attempts included: see modal_billing below"
            ),
            "modal_billing": {
                "source": "modal billing report --for today (2026-12-08), solbaxbench-offline-grpo apps",
                "apps": {
                    "ap-PJyTtZlCOcE": {"what": "first attempt, killed while the image was still building", "usd": 0.00226},
                    "ap-UeS1E8iDjxY": {"what": "attempt 2, container import crash on a host-path read", "usd": 0.00018},
                    "ap-yC4RxAgCbtu": {"what": "attempt 3, staged dataset invisible to the container", "usd": 0.02875},
                    "ap-C1feV0dNSYq": {
                        "what": "attempt 4, trained and saved checkpoint-10, then crashed in the memory sampler",
                        "usd": 1.68721,
                    },
                    "ap-qZs1uVdE8Mi": {"what": "clean 10-step smoke (this report)", "usd": 1.59151},
                    "ap-gBfORnUeAc2": {"what": "checkpoint-10 vLLM reload and 5 probes (this report)", "usd": 0.41956},
                },
                "all_in_usd": 3.7295,
                "clean_runs_usd": 2.01107,
            },
            "training": {
                "gpu": "H200:4",
                "gpu_seconds": train_report.get("gpu_seconds"),
                "usd": train_report.get("est_usd"),
                "rate_usd_per_gpu_second": USD_PER_GPU_SECOND,
            },
            "reload": {
                "gpu": "H200",
                "gpu_seconds": verify_report.get("gpu_seconds"),
                "usd": verify_report.get("est_usd"),
                "rate_usd_per_gpu_second": USD_PER_GPU_SECOND,
            },
            "g5_total_usd": round(
                float(train_report.get("est_usd") or 0.0) + float(verify_report.get("est_usd") or 0.0), 4
            ),
            "budget_usd": G5_GPU_BUDGET_USD,
        },
        "g6_projection": projection,
        "local_grading": {
            "grader": "scripts/foundry_grader.py",
            "solc": "0.8.24",
            "completions_graded": len(trained_grades) + len(base_grades),
            "wall_clock_seconds": round(grading_seconds, 1),
            "seconds_per_completion": round(cpu_per_completion, 2),
            "usd": 0.0,
        },
        "evidence_hashes": {},
        "open_questions": [
            "the positive-advantage KL mean peaked at "
            f"{steps.get('kl_mean_max')} and crossed the 0.5 guardrail on step(s) "
            f"{steps.get('kl_steps_over_guardrail') or 'none'}; it is one excursion, not a trend (the last steps sit "
            "at 0.26-0.30), but a 50-80 step round at learning_rate 5.0e-06 would spend far longer in that regime: the "
            "reviewer should choose between lowering learning_rate to 2.5e-06, raising kl_beta to 0.05, or keeping the "
            "pinned pins and letting G6's abort guardrail stop the round",
            "grad norms reach "
            f"{steps.get('grad_norm_max')} before clipping at max_grad_norm 1.0, and one step's loss is negative "
            "(dapo's prob-weighted form allows it): finite, but not yet a converged run",
            "the smoke's five probes are one completion per prompt at the frozen eval settings; they inspect behaviour, they do not measure it",
            "the KL reference sweep and model load dominate the smoke's fixed overhead, so G6's per-round training cost is projected from the measured step time, not from this run's total",
            "prompt truncation at max_prompt_length 2560 affects "
            f"{prompt_pressure['rows_over_cap']}/{prompt_pressure['rows']} smoke rows and is a length budget, not a parity gap",
        ],
    }

    (EVIDENCE / "smoke_probes.json").write_text(
        json.dumps(
            {
                "schema_version": "solbaxbench.g5_smoke_probes.v1",
                "base_arm": {"model": "google/gemma-4-26B-A4B-it", "revision": "4d7ae498…", "seed": 20261213, "sample": 0},
                "trained_arm": {"checkpoint": "checkpoint-10", "sampling": {"temperature": 0.6, "top_p": 0.95, "seed": 0}},
                "probes": probe_rows,
            },
            indent=2,
        )
        + "\n",
        encoding="utf-8",
    )

    write_sample_completions(
        probes=probes,
        base=base_grades,
        trained=trained_grades,
        base_raw={probe["task_id"]: base_raw[(probe["task_id"], 0)] for probe in probes},
        base_recorded={probe["task_id"]: base_graded[(probe["task_id"], 0)] for probe in probes},
        trained_raw=trained_raw,
        path=EVIDENCE / "sample_completions.md",
    )

    evidence_files = [
        "scripts/score_offline_grpo_solbax.py",
        "scripts/build_g5_smoke_dataset.py",
        "configs/gemma4-26b-a4b-solbaxbench-offline-grpo.yaml",
        "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml",
        "configs/modal_train_solbaxbench.py",
        "data/offline_grpo_smoke.jsonl",
        "gate_evidence/G5/smoke_curriculum_manifest.json",
        "gate_evidence/G5/smoke_metrics.jsonl",
        "gate_evidence/G5/smoke_probes.json",
        "gate_evidence/G5/sample_completions.md",
        "gate_evidence/G5/template_parity_thinking_off_20.json",
        # This report is not in its own map: a file cannot carry its own finished hash. gates.json records it.
        "eval_results/g5_smoke/g5-smoke-nothink_train_run.json",
        "eval_results/g5_smoke/verify_checkpoint_vllm_raw.json",
    ]
    report["evidence_hashes"] = {
        path: sha256_file(ROOT / path) for path in evidence_files if (ROOT / path).is_file()
    }
    (EVIDENCE / "smoke_report.json").write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")

    print(
        f"steps logged {steps['steps_logged']}/{steps['expected_steps']} "
        f"losses finite {steps['all_losses_finite']} grad norms finite {steps['all_grad_norms_finite']} "
        f"loss {steps['loss_first']} -> {steps['loss_last']}"
    )
    print(
        f"checkpoint {checkpoint.get('latest')} gathered {checkpoint.get('gathered_hf_checkpoint')} "
        f"weights_updated {weight_delta.get('weights_updated')}"
    )
    print(
        f"reload {report['reload']['status']} solidity answers {solvable_blocks}/{len(probes)} "
        f"single-block {valid_blocks}/{len(probes)} truncated {truncated_rows} "
        f"probe parity {trained_parity['matched']}/{trained_parity['checked']}"
    )
    print(
        "foundry on probes: "
        + ", ".join(
            f"{key} base {value['base']}/{value['of']} ckpt10 {value['checkpoint10']}/{value['of']}"
            for key, value in report["reload"]["foundry"].items()
            if isinstance(value, dict) and {"base", "checkpoint10"} <= set(value)
        )
    )
    print(
        f"G5 spend ${report['cost']['g5_total_usd']} of ${G5_GPU_BUDGET_USD}; "
        f"G6 projected ${projection['total']['gpu_usd']} / {projection['total']['wall_clock_hours']}h wall clock"
    )
    print(f"wrote {metrics_path}, {EVIDENCE / 'smoke_probes.json'}, {EVIDENCE / 'sample_completions.md'}, {EVIDENCE / 'smoke_report.json'}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
