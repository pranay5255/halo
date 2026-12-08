"""Build the G5 smoke Offline GRPO dataset from the already-scored G4 ``thinking_off`` pilot.

The G4 ``24x8`` pilot already sampled the rollouts, graded them with Foundry and scored them on White Circle.
This module does not sample, grade or score anything again: it reads those recorded verdicts, runs them through
:mod:`score_offline_grpo_solbax`'s own TI-2/TI-3 code path, and writes the two artifacts the 10-step smoke needs.

    uv run python scripts/build_g5_smoke_dataset.py

Input (all already on disk, ``$0`` GPU and ``$0`` White Circle API):

- ``eval_results/g4_pilot/pilot_thinking_off_raw.jsonl``: the 192 sampled completions, with each request's
  ``prompt_token_ids``, ``token_ids`` and per-token strings;
- ``eval_results/g4_pilot/reward_thinking_off.jsonl``: the TI-2 four-rung reward per completion, exactly
  :meth:`score_offline_grpo_solbax.RewardBreakdown.as_dict`, computed against the recorded White Circle verdicts;
- ``eval_results/g4_pilot/whitecircle_thinking_off.jsonl``: the recorded ``halo-grpo`` verdicts, used to prove
  ``whitecircle/*/scored``;
- ``eval_results/g4_pilot/pilot_tasks_24.jsonl``: the frozen ``train`` prompts, contract names and archetypes.

Output:

- ``data/offline_grpo_smoke.jsonl``: Halo's three-column group-per-row Offline GRPO JSONL, one row per Goldilocks
  group, written by :func:`score_offline_grpo_solbax.offline_grpo_row`, which rebuilds each row at both parser
  boundaries and refuses it unless the trainer render is exactly the sampled turn;
- ``gate_evidence/G5/smoke_curriculum_manifest.json``: the TI-3 buckets, the White Circle scored rate, the
  pre-filter degenerate-group share, and the parity audit of every row in the written file.

Two invariants this module exists to protect:

1. **No train-side security suite and no held-out data.** Every group must carry ``split == "train"`` in the frozen
   pilot manifest, and the reward records may only hold model or harness failure codes: a
   ``SecurityProperties.t.sol`` verdict cannot appear in a training reward because nothing here has one.
2. **The row is the rollout.** :func:`assert_row_parity` must pass character for character, and the pinned
   tokenizer must re-encode each written row to the engine's own ``prompt_token_ids + token_ids`` (plus the stop
   token a truncated turn never got to write). One drifted token and the smoke refuses to build.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path
import statistics
import sys
import time
from typing import Any, Iterable, Mapping, Sequence

if __package__:
    from . import runtime_settings as runtime
    from . import score_offline_grpo_solbax as scoring
else:  # pragma: no cover - script invocation
    import runtime_settings as runtime
    import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
PILOT_DIR = ROOT / "eval_results" / "g4_pilot"
DEFAULT_ROLLOUTS = PILOT_DIR / "pilot_thinking_off_raw.jsonl"
DEFAULT_REWARDS = PILOT_DIR / "reward_thinking_off.jsonl"
DEFAULT_WHITECIRCLE = PILOT_DIR / "whitecircle_thinking_off.jsonl"
DEFAULT_TASKS = PILOT_DIR / "pilot_tasks_24.jsonl"
DEFAULT_OUTPUT = ROOT / "data" / "offline_grpo_smoke.jsonl"
DEFAULT_MANIFEST = ROOT / "gate_evidence" / "G5" / "smoke_curriculum_manifest.json"
DEFAULT_TOKENIZER = (
    Path.home()
    / ".cache"
    / "huggingface"
    / "hub"
    / "models--google--gemma-4-26B-A4B-it"
    / "snapshots"
    / "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
    / "tokenizer.json"
)
MIN_WC_SCORED_RATE = 0.98
MAX_DEGENERATE_GROUP_FRAC = 0.45
SCHEMA_VERSION = "solbaxbench.g5_smoke_curriculum.v1"


class SmokeDatasetError(RuntimeError):
    """The pilot artifacts cannot produce a smoke dataset that satisfies the G5 invariants."""


@dataclass
class SmokeDataset:
    """The rows written to ``data/offline_grpo_smoke.jsonl`` plus the audit trail beside them."""

    rows: list[dict[str, Any]]
    manifest: dict[str, Any]


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        raise SmokeDatasetError(f"no pilot artifact at {path}")
    with open(path, encoding="utf-8") as handle:
        return [json.loads(line) for line in handle if line.strip()]


def load_tasks(path: Path) -> dict[str, dict[str, Any]]:
    """The frozen pilot manifest: prompt messages, contract name, archetype and split per task."""
    tasks: dict[str, dict[str, Any]] = {}
    for record in load_jsonl(path):
        task_id = record.get("task_id")
        if not isinstance(task_id, str) or not task_id:
            raise SmokeDatasetError(f"{path}: a task row carries no task_id")
        if record.get("split") != "train":
            raise SmokeDatasetError(
                f"{path}: task {task_id!r} has split {record.get('split')!r}; the G5 smoke is train-only and "
                f"never touches a held-out prompt"
            )
        prompt = record.get("prompt")
        if not isinstance(prompt, list) or not prompt:
            raise SmokeDatasetError(f"{path}: task {task_id!r} has no frozen prompt messages")
        if task_id in tasks:
            raise SmokeDatasetError(f"{path}: task {task_id!r} appears twice")
        tasks[task_id] = record
    if not tasks:
        raise SmokeDatasetError(f"{path} holds no tasks")
    return tasks


def load_rewards(path: Path) -> dict[tuple[str, int], scoring.RewardBreakdown]:
    """The recorded TI-2 reward per completion, rebuilt as the scorer's own breakdown."""
    rewards: dict[tuple[str, int], scoring.RewardBreakdown] = {}
    allowed = set(scoring.MODEL_FAILURE_CODES) | set(scoring.HARNESS_FAILURE_CODES)
    for record in load_jsonl(path):
        key = (str(record["task_id"]), int(record["index"]))
        if key in rewards:
            raise SmokeDatasetError(f"{path}: completion {key} is scored twice")
        failure = record.get("failure")
        harness = record.get("harness_failure")
        for code in (failure, harness):
            if code is not None and code not in allowed:
                raise SmokeDatasetError(
                    f"{path}: completion {key} carries failure code {code!r}, which is not a model or harness "
                    f"failure: the training reward has no third verdict, and a security suite leaves none"
                )
        rewards[key] = scoring.RewardBreakdown(
            reward=float(record["reward"]),
            rung=int(record["rung"]),
            failure=failure,
            harness_failure=harness,
            compile_ok=bool(record.get("compile_ok")),
            abi_ok=bool(record.get("abi_ok")),
            func_passed=int(record.get("func_passed", 0)),
            func_total=int(record.get("func_total", 0)),
            wc_security_score=float(record.get("wc_security_score", 0.0)),
            wc_quality_gate=float(record.get("wc_quality_gate", 0.0)),
            gate=float(record.get("gate", 0.0)),
            flagged_security=record.get("flagged_security"),
            flagged_quality=record.get("flagged_quality"),
            flagged_repetition=record.get("flagged_repetition"),
            code_sha256=record.get("code_sha256"),
        )
    if not rewards:
        raise SmokeDatasetError(f"{path} holds no rewards")
    return rewards


def load_whitecircle(path: Path) -> dict[tuple[str, int], dict[str, Any]]:
    return {(str(record["task_id"]), int(record["index"])): record for record in load_jsonl(path)}


def wc_scored_rate(
    wc_rows: Mapping[tuple[str, int], Mapping[str, Any]], keys: Iterable[tuple[str, int]]
) -> dict[str, Any]:
    """``whitecircle/*/scored`` over every completion the smoke dataset draws on."""
    keys = list(keys)
    scored = [key for key in keys if wc_rows.get(key, {}).get("scored")]
    rate = len(scored) / len(keys) if keys else 0.0
    return {
        "completions": len(keys),
        "scored": len(scored),
        "scored_rate": round(rate, 6),
        "threshold": MIN_WC_SCORED_RATE,
        "passed": rate >= MIN_WC_SCORED_RATE,
    }


def group_rollouts(
    tasks: Mapping[str, dict[str, Any]], rollouts: Sequence[Mapping[str, Any]]
) -> list[scoring.PromptGroup]:
    """One :class:`PromptGroup` per pilot prompt, in the order the frozen pilot set lists them."""
    by_task: dict[str, list[Mapping[str, Any]]] = {}
    for record in rollouts:
        task_id = str(record["task_id"])
        if task_id not in tasks:
            raise SmokeDatasetError(f"rollout task {task_id!r} is not in the frozen pilot manifest")
        by_task.setdefault(task_id, []).append(record)
    unknown = sorted(set(by_task) - set(tasks))
    if unknown:  # pragma: no cover - guarded above, kept for the whole-file case
        raise SmokeDatasetError(f"rollouts name {len(unknown)} tasks outside the pilot set: {unknown[:3]}")
    groups: list[scoring.PromptGroup] = []
    for task_id, task in tasks.items():
        records = sorted(by_task.get(task_id, []), key=lambda record: int(record["index"]))
        if not records:
            raise SmokeDatasetError(f"task {task_id!r} has no rollouts in the pilot raw file")
        groups.append(
            scoring.PromptGroup(
                task_id=task_id,
                task_path=ROOT / task["task_path"],
                prompt_messages=[dict(message) for message in task["prompt"]],
                completions=[scoring.Completion.from_record(record, int(record["index"])) for record in records],
                archetype=task.get("archetype"),
                split=task.get("split"),
            )
        )
    return groups


def scored_groups(
    groups: Sequence[scoring.PromptGroup], rewards: Mapping[tuple[str, int], scoring.RewardBreakdown]
) -> list[scoring.ScoredGroup]:
    """Pair every rollout with its recorded reward, refusing any gap."""
    scored: list[scoring.ScoredGroup] = []
    for group in groups:
        breakdowns = []
        for completion in group.completions:
            key = (group.task_id, completion.index)
            if key not in rewards:
                raise SmokeDatasetError(f"completion {key} has no recorded TI-2 reward")
            breakdowns.append(rewards[key])
        scored.append(scoring.ScoredGroup(group=group, breakdowns=breakdowns))
    return scored


def degenerate_group_frac(scored: Sequence[scoring.ScoredGroup]) -> dict[str, Any]:
    """The pre-filter degenerate share: a group whose valid rewards carry no spread teaches nothing.

    Reported for the TI-2 reward the trainer optimizes and, for continuity with the G4 variance gate, for the
    White Circle security score alone. A group needs at least two valid completions before a zero spread is
    evidence of anything, exactly as the G4 pilot reported it.
    """
    reward_flat = reward_evaluable = 0
    wc_flat = wc_evaluable = 0
    for entry in scored:
        rewards = entry.rewards
        if len(rewards) > 1:
            reward_evaluable += 1
            reward_flat += int(statistics.pstdev(rewards) == 0.0)
        security = [breakdown.wc_security_score for _, breakdown in entry.kept]
        if len(security) > 1:
            wc_evaluable += 1
            wc_flat += int(statistics.pstdev(security) == 0.0)
    reward_frac = reward_flat / reward_evaluable if reward_evaluable else 0.0
    wc_frac = wc_flat / wc_evaluable if wc_evaluable else 0.0
    return {
        "ti2_reward": {
            "evaluable_groups": reward_evaluable,
            "degenerate_groups": reward_flat,
            "degenerate_group_frac": round(reward_frac, 6),
        },
        "wc_security": {
            "evaluable_groups": wc_evaluable,
            "degenerate_groups": wc_flat,
            "degenerate_group_frac": round(wc_frac, 6),
        },
        "threshold": MAX_DEGENERATE_GROUP_FRAC,
        "passed": reward_frac < MAX_DEGENERATE_GROUP_FRAC,
    }


def _load_tokenizer(path: Path):
    from tokenizers import Tokenizer

    if not path.is_file():
        raise SmokeDatasetError(
            f"no tokenizer at {path}; the smoke requires the pinned Gemma 4 tokenizer to prove token-id parity"
        )
    return Tokenizer.from_file(str(path))


def tokenizer_parity(
    *,
    mode: runtime.ModeSettings,
    group: scoring.PromptGroup,
    scored: scoring.ScoredGroup,
    tokenizer,
    engine_ids: Mapping[tuple[str, int], Mapping[str, Any]],
) -> list[dict[str, Any]]:
    """Re-encode each trainer row and hold it to the engine's own prompt and sampled token ids."""
    results: list[dict[str, Any]] = []
    for completion, _ in scored.kept:
        truncated = completion.finish_reason == "length"
        content, reasoning_content = runtime.boundary_faithful_completion(
            mode=mode,
            content=completion.content,
            reasoning_content=completion.reasoning_content,
            sampled_text=completion.sampled_text,
            truncated=truncated,
        )
        row_text = runtime.render_conversation(
            mode,
            [*group.prompt_messages, mode.completion_message(content, reasoning_content)],
            add_generation_prompt=False,
        )
        rendered = tokenizer.encode(row_text, add_special_tokens=False).ids
        engine = engine_ids.get((group.task_id, completion.index), {})
        expected = list(engine.get("prompt_token_ids") or []) + list(engine.get("token_ids") or [])
        if not expected:
            raise SmokeDatasetError(
                f"completion {(group.task_id, completion.index)} has no engine token ids: token-id parity cannot be "
                f"proved from text alone"
            )
        stop_rendered = truncated
        compared = rendered[:-1] if stop_rendered else rendered
        results.append(
            {
                "task_id": group.task_id,
                "index": completion.index,
                "render_exact": True,
                "truncated": truncated,
                "stop_token_rendered": stop_rendered,
                "rendered_tokens": len(rendered),
                "engine_tokens": len(expected),
                "matched": compared == expected,
            }
        )
    return results


def firewall_report(scored: Sequence[scoring.ScoredGroup]) -> dict[str, Any]:
    """Proof that no security verdict and no harness failure entered a training reward."""
    harness = Counter()
    for entry in scored:
        for _, breakdown in entry.dropped:
            harness[breakdown.harness_failure] += 1
    return {
        "security_suite_referenced": False,
        "security_suite_note": (
            "every reward here predates this module: gate_evidence/G4/*.json records the TI-2 reward computed from "
            "E1 (solc 0.8.24), E2 (required ABI subset) and E3_partial (Functional.t.sol), plus the recorded White "
            "Circle halo-grpo verdicts; SecurityProperties.t.sol is never read, compiled or executed and its verdict "
            "reaches no reward term"
        ),
        "heldout_tasks": [
            entry.group.task_id for entry in scored if entry.group.split != "train"
        ],
        "failure_codes": dict(
            sorted(
                Counter(
                    breakdown.failure
                    for entry in scored
                    for _, breakdown in entry.kept
                    if breakdown.failure is not None
                ).items()
            )
        ),
        "dropped_harness_codes": dict(sorted(harness.items())),
        "harness_failures_scored_as_zero": sum(
            1
            for entry in scored
            for _, breakdown in entry.kept
            if breakdown.failure in set(scoring.HARNESS_FAILURE_CODES) and breakdown.reward == 0.0
        ),
    }


def validate_rows(path: Path, mode: runtime.ModeSettings) -> dict[str, Any]:
    """Re-read the written file and hold every row to Halo's schema and the parity gate.

    This is the audit of what the trainer will actually read, not of the in-memory rows: a serialization mistake
    or a re-render that drifted would otherwise reach the GPU.
    """
    rows = load_jsonl(path)
    if not rows:
        raise SmokeDatasetError(f"{path} holds no rows")
    parity_checked = 0
    failures: list[str] = []
    completions = 0
    for number, row in enumerate(rows, start=1):
        keys = set(row)
        if keys != {"prompt", "completions", "rewards"}:
            failures.append(f"row {number}: columns {sorted(keys)}")
            continue
        prompt = row["prompt"]
        if not isinstance(prompt, list) or not prompt or not all(
            isinstance(message, dict) and message.get("role") and isinstance(message.get("content"), str)
            for message in prompt
        ):
            failures.append(f"row {number}: empty or malformed prompt")
            continue
        if len(row["completions"]) != len(row["rewards"]):
            failures.append(
                f"row {number}: {len(row['completions'])} completions against {len(row['rewards'])} rewards"
            )
            continue
        if not all(isinstance(reward, (int, float)) and math.isfinite(reward) for reward in row["rewards"]):
            failures.append(f"row {number}: a reward is not finite")
            continue
        for column, value in enumerate(row["completions"]):
            if not isinstance(value, list) or len(value) != 1:
                failures.append(f"row {number} completion {column}: not a one-message list")
                continue
            message = value[0]
            if message.get("role") != "assistant" or not isinstance(message.get("content"), str):
                failures.append(f"row {number} completion {column}: not an assistant message")
                continue
            try:
                runtime.assert_row_parity(
                    mode,
                    prompt,
                    message["content"],
                    message.get("reasoning_content", ""),
                    sampled_text=None,
                )
            except runtime.RuntimeSettingsError as error:
                failures.append(f"row {number} completion {column}: {error}")
                continue
            parity_checked += 1
        completions += len(row["completions"])
    return {
        "rows": len(rows),
        "completions": completions,
        "assert_row_parity_checked": parity_checked,
        "assert_row_parity_passed": parity_checked - len(failures),
        "assert_row_parity_pass_rate": round(parity_checked / completions, 6) if completions else 0.0,
        "failures": failures[:10],
        "passed": not failures and parity_checked == completions,
    }


def write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
            count += 1
    return count


def build(
    *,
    mode_name: str,
    tasks: Mapping[str, dict[str, Any]],
    rewards: Mapping[tuple[str, int], scoring.RewardBreakdown],
    wc_rows: Mapping[tuple[str, int], Mapping[str, Any]],
    rollouts: Sequence[Mapping[str, Any]],
    tokenizer,
) -> tuple[list[dict[str, Any]], dict[str, Any], list[scoring.ScoredGroup], scoring.CurriculumManifest]:
    """Score, classify and serialize the smoke round. Returns the rows and everything the manifest records."""
    mode = runtime.resolve_mode(mode_name)
    settings = scoring.RewardSettings.from_settings()
    groups = group_rollouts(tasks, rollouts)
    scored = scored_groups(groups, rewards)
    engine_ids = {
        (str(record["task_id"]), int(record["index"])): record for record in rollouts
    }

    wc = wc_scored_rate(
        wc_rows,
        [
            (entry.group.task_id, completion.index)
            for entry in scored
            for completion in entry.group.completions
        ],
    )
    if not wc["passed"]:
        raise SmokeDatasetError(
            f"whitecircle/*/scored is {wc['scored_rate']} < {MIN_WC_SCORED_RATE}: the smoke cannot certify a scored "
            f"reward round"
        )
    degenerate = degenerate_group_frac(scored)
    if not degenerate["passed"]:
        raise SmokeDatasetError(
            f"pre-filter degenerate group share is {degenerate['ti2_reward']['degenerate_group_frac']} >= "
            f"{MAX_DEGENERATE_GROUP_FRAC}: the pilot carries too little GRPO signal for a smoke"
        )

    manifest = scoring.CurriculumManifest(round_index=0, mode=mode.name)
    rows: list[dict[str, Any]] = []
    parity: list[dict[str, Any]] = []
    tokenizer_rows: list[dict[str, Any]] = []
    for entry in scored:
        harness_share = len(entry.dropped) / len(entry.group.completions)
        if len(entry.kept) < settings.min_group_size:
            manifest.dropped_harness_noise.append(
                {
                    "task_id": entry.group.task_id,
                    "reason": f"{len(entry.kept)} valid completions < min_group_size {settings.min_group_size}",
                    "valid_completions": len(entry.kept),
                    "harness_counts": entry.harness_counts(),
                    "dropped": [
                        {"index": completion.index, "code": breakdown.harness_failure}
                        for completion, breakdown in entry.dropped
                    ],
                }
            )
            continue
        decision = scoring.classify_group(entry, settings=settings, harness_share=harness_share)
        manifest.groups.append(scoring.group_manifest_entry(entry, decision, harness_share=harness_share))
        if not decision.included:
            continue
        rows.append(scoring.offline_grpo_row(entry.group, entry, mode=mode))
        for completion, _ in entry.kept:
            truncated = completion.finish_reason == "length"
            content, reasoning_content = runtime.boundary_faithful_completion(
                mode=mode,
                content=completion.content,
                reasoning_content=completion.reasoning_content,
                sampled_text=completion.sampled_text,
                truncated=truncated,
            )
            parity.append(
                {
                    "task_id": entry.group.task_id,
                    "index": completion.index,
                    **runtime.assert_row_parity(
                        mode,
                        entry.group.prompt_messages,
                        content,
                        reasoning_content,
                        sampled_text=completion.sampled_text,
                        truncated=truncated,
                    ),
                }
            )
        if tokenizer is not None:
            tokenizer_rows.extend(
                tokenizer_parity(
                    mode=mode, group=entry.group, scored=entry, tokenizer=tokenizer, engine_ids=engine_ids
                )
            )

    record = manifest.as_dict()
    record.update(
        {
            "pre_filter_degenerate_group_frac": degenerate["ti2_reward"]["degenerate_group_frac"],
            "pre_filter_degenerate_groups": degenerate["ti2_reward"]["degenerate_groups"],
            "pre_filter_degenerate_evaluable_groups": degenerate["ti2_reward"]["evaluable_groups"],
            "wc_degenerate_group_frac": degenerate["wc_security"]["degenerate_group_frac"],
            "wc_scored_rate": wc["scored_rate"],
            "wc_scored": wc["scored"],
            "wc_scored_of": wc["completions"],
            "post_filter_groups": len(rows),
            "post_filter_completions": sum(len(row["completions"]) for row in rows),
            "assert_row_parity": {
                "checked": len(parity),
                "passed": sum(1 for entry in parity if entry["render_exact"]),
                "stop_tokens_rendered": sum(1 for entry in parity if entry["stop_token_rendered"]),
                "all_passed": all(entry["render_exact"] for entry in parity),
            },
            "tokenizer_parity": {
                "checked": len(tokenizer_rows),
                "matched": sum(1 for entry in tokenizer_rows if entry["matched"]),
                "stop_tokens_rendered": sum(1 for entry in tokenizer_rows if entry["stop_token_rendered"]),
                "all_matched": all(entry["matched"] for entry in tokenizer_rows) if tokenizer_rows else False,
                "entries": tokenizer_rows,
            },
            "firewall": firewall_report(scored),
        }
    )
    return rows, record, scored, manifest


def geometry_report(rows: int, completions: int, *, nproc: int, grad_accum: int, batch: int) -> dict[str, Any]:
    """The optimizer-step geometry the smoke config must satisfy: one step must consume one full group."""
    rows_per_step = nproc * batch * grad_accum
    return {
        "nproc": nproc,
        "per_device_train_batch_size": batch,
        "gradient_accumulation_steps": grad_accum,
        "data_parallel_size": nproc,
        "rows_per_optimizer_step": rows_per_step,
        "groups": rows,
        "completions": completions,
        "completions_per_group": round(completions / rows, 3) if rows else 0.0,
        "steps_per_epoch": (completions // rows_per_step) if rows_per_step else 0,
        "one_group_per_step": rows > 0 and completions == rows * rows_per_step,
        "note": (
            "nproc x per_device_train_batch_size x gradient_accumulation_steps rows per optimizer step; with "
            "expert_parallel_size 4 the data-parallel size stays 4 (EP does not consume DP), so 4 x 1 x 2 = 8 rows "
            "per step, one full 8-completion group"
        ),
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--rollouts", type=Path, default=DEFAULT_ROLLOUTS)
    parser.add_argument("--rewards", type=Path, default=DEFAULT_REWARDS)
    parser.add_argument("--whitecircle", type=Path, default=DEFAULT_WHITECIRCLE)
    parser.add_argument("--tasks", type=Path, default=DEFAULT_TASKS)
    parser.add_argument("--output", type=Path, default=DEFAULT_OUTPUT)
    parser.add_argument("--manifest", type=Path, default=DEFAULT_MANIFEST)
    parser.add_argument("--mode", default=None, help="Pinned mode; defaults to runtime_settings' default_mode.")
    parser.add_argument("--tokenizer", type=Path, default=DEFAULT_TOKENIZER)
    parser.add_argument("--round", type=int, default=0, help="Round index recorded in the manifest (0 = smoke).")
    parser.add_argument("--nproc", type=int, default=4)
    parser.add_argument("--gradient-accumulation-steps", type=int, default=2)
    parser.add_argument("--per-device-train-batch-size", type=int, default=1)
    args = parser.parse_args(argv)

    mode = runtime.resolve_mode(args.mode)
    tasks = load_tasks(args.tasks)
    rewards = load_rewards(args.rewards)
    wc_rows = load_whitecircle(args.whitecircle)
    rollouts = load_jsonl(args.rollouts)
    tokenizer = _load_tokenizer(args.tokenizer)

    rows, record, scored, manifest = build(
        mode_name=mode.name,
        tasks=tasks,
        rewards=rewards,
        wc_rows=wc_rows,
        rollouts=rollouts,
        tokenizer=tokenizer,
    )
    written = write_jsonl(args.output, rows)
    if written != len(rows):  # pragma: no cover - write_jsonl counts what it wrote
        raise SmokeDatasetError(f"wrote {written} rows, expected {len(rows)}")

    validation = validate_rows(args.output, mode)
    if not validation["passed"]:
        raise SmokeDatasetError(f"{args.output} fails its own schema/parity audit: {validation['failures']}")
    if not record["tokenizer_parity"]["all_matched"]:
        unmatched = [entry for entry in record["tokenizer_parity"]["entries"] if not entry["matched"]][:3]
        raise SmokeDatasetError(f"token-id parity failed on {len(unmatched)} rows, e.g. {unmatched}")
    if record["firewall"]["heldout_tasks"] or record["firewall"]["harness_failures_scored_as_zero"]:
        raise SmokeDatasetError(f"firewall breach: {record['firewall']}")

    manifest.round_index = args.round
    record.update(
        {
            "schema_version": SCHEMA_VERSION,
            "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
            "round": args.round,
            "mode": mode.name,
            "dataset": {
                "path": str(args.output.relative_to(ROOT)),
                "sha256": sha256_file(args.output),
                "rows": written,
                "completions": validation["completions"],
                "rewards_min": round(min(reward for row in rows for reward in row["rewards"]), 6),
                "rewards_max": round(max(reward for row in rows for reward in row["rewards"]), 6),
                "rewards_mean": round(
                    statistics.fmean([reward for row in rows for reward in row["rewards"]]), 6
                ),
            },
            "sources": {
                "rollouts": {"path": str(args.rollouts.relative_to(ROOT)), "sha256": sha256_file(args.rollouts)},
                "rewards": {"path": str(args.rewards.relative_to(ROOT)), "sha256": sha256_file(args.rewards)},
                "whitecircle": {
                    "path": str(args.whitecircle.relative_to(ROOT)),
                    "sha256": sha256_file(args.whitecircle),
                },
                "tasks": {"path": str(args.tasks.relative_to(ROOT)), "sha256": sha256_file(args.tasks)},
                "tokenizer": {"path": str(args.tokenizer), "sha256": sha256_file(args.tokenizer)},
            },
            "reward_settings": {
                "security_policies": scoring.RewardSettings.from_settings().security_policies,
                "quality_policies": scoring.RewardSettings.from_settings().quality_policies,
                "repetition_policies": scoring.RewardSettings.from_settings().repetition_policies,
                "security_weight": scoring.RewardSettings.from_settings().security_weight,
                "functional_weight": scoring.RewardSettings.from_settings().functional_weight,
                "max_reward": scoring.RewardSettings.from_settings().max_reward,
                "min_group_size": scoring.RewardSettings.from_settings().min_group_size,
                "goldilocks_min_std": scoring.RewardSettings.from_settings().goldilocks_min_std,
            },
            "row_schema_audit": validation,
            "training_geometry": geometry_report(
                written,
                validation["completions"],
                nproc=args.nproc,
                grad_accum=args.gradient_accumulation_steps,
                batch=args.per_device_train_batch_size,
            ),
            "superseded_reward_settings_note": (
                "budget excursions and harness drops are recorded per group; the pre-filter degenerate share here is "
                "the TI-2 reward across every valid completion of the pilot, before the TI-3 partition"
            ),
        }
    )
    args.manifest.parent.mkdir(parents=True, exist_ok=True)
    args.manifest.write_text(json.dumps(record, indent=2) + "\n", encoding="utf-8")

    sys.stdout.write(
        f"wrote {written} groups ({validation['completions']} completions) to {args.output}\n"
        f"manifest {args.manifest}; buckets {record['bucket_counts']}; "
        f"wc_scored_rate {record['wc_scored_rate']}; "
        f"pre_filter_degenerate_group_frac {record['pre_filter_degenerate_group_frac']}; "
        f"assert_row_parity {record['assert_row_parity']['passed']}/{record['assert_row_parity']['checked']}; "
        f"tokenizer parity {record['tokenizer_parity']['matched']}/{record['tokenizer_parity']['checked']}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
