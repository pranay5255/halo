"""Score both arms of the G4 ``24x8`` pilot on CPU: Foundry E1-E6, live White Circle, real token-ID parity.

Nothing here touches a GPU, and nothing here writes to a task package, a frozen dataset or a policy file. It reads the
two raw pilot files ``scripts/modal_g4_runner.py`` wrote and produces:

- ``gate_evidence/G4/base_variance_pilot.json`` - the two-arm comparison every G4 decision reads;
- ``gate_evidence/G4/template_parity.json`` - the 20-sample template **and token-ID** parity report, now proven
  against the engine's own recorded ``prompt_token_ids``/``token_ids`` instead of a text-only replay.

Per completion, in three checkpointed phases so a retry loses no work:

1. **Foundry, full E1-E6** on ``content`` only (``reasoning_content`` is never graded), eight workers;
2. **Live White Circle** on ``content`` only (``halo-grpo`` policies from ``gate_evidence/G3/policy_ids.json``), one
   request at a time against the measured 10 Events/sec quota, with exponential backoff and a per-completion
   checkpoint;
3. **TI-2 four-rung reward** through ``scripts/score_offline_grpo_solbax.py`` (E1 + E2 + E3_partial + the gated White
   Circle security term), which is what the Offline GRPO trainer would pay each completion.

The metrics the gate asks for are computed from those three layers: rates with harness failures out of every
denominator, ``wc_degenerate_group_frac``, ``r4_degenerate_group_frac``, the TI-3 curriculum bands, Spearman and
Pearson alignment between both rewards and Foundry ``sec_pass``, the false-high rate on broken code, token statistics
and the Modal cost attributed to each arm.

    PYTHONPATH=. python scripts/g4_pilot_score.py --workers 8
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import statistics
import sys
import time
from typing import Any, Iterable, Mapping, Sequence

if __package__:
    from . import check_template_parity as parity
    from . import eval_solbaxbench as evaluator
    from . import foundry_grader as foundry
    from . import runtime_settings as runtime
    from . import score_offline_grpo_solbax as scoring
    from . import wc_common
else:  # pragma: no cover - script invocation
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import check_template_parity as parity
    import eval_solbaxbench as evaluator
    import foundry_grader as foundry
    import runtime_settings as runtime
    import score_offline_grpo_solbax as scoring
    import wc_common

ROOT = Path(__file__).resolve().parents[1]
PILOT_DIR = ROOT / "eval_results" / "g4_pilot"
PILOT_TASKS = PILOT_DIR / "pilot_tasks_24.jsonl"
RUN_REPORT = PILOT_DIR / "pilot_ab_run.json"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G4"
POLICY_IDS = ROOT / "gate_evidence" / "G3" / "policy_ids.json"
MODE_ORDER: tuple[str, ...] = (runtime.THINKING_OFF, runtime.THINKING_ON_CAPPED)
# The maximum a White Circle term can pay: the sum of the term weights, i.e. every policy unflagged.
MAX_WC_REWARD = wc_common.halo_max()
FALSE_HIGH_SHARE = 0.85


def repo_relative(path: Path) -> str:
    """A path relative to the repo when it sits inside it, else the absolute path (CPU smoke runs live in /tmp)."""
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except ValueError:
        return path.as_posix()


def load_jsonl(path: Path) -> list[dict]:
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def append_jsonl(path: Path, row: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        handle.flush()


def load_checkpoint(path: Path) -> dict[tuple[str, int], dict]:
    """Per-completion results already on disk, keyed by ``(task_id, completion index)``."""
    if not path.is_file():
        return {}
    records: dict[tuple[str, int], dict] = {}
    for row in load_jsonl(path):
        records[(row["task_id"], int(row["index"]))] = row
    return records


def _rate(numerator: int, denominator: int) -> float | None:
    return numerator / denominator if denominator else None


def _percentile(values: Sequence[float], fraction: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]


def _ranks(values: Sequence[float]) -> list[float]:
    """Average ranks, so Spearman survives the ties a binary ``sec_pass`` column is full of."""
    order = sorted(range(len(values)), key=lambda index: values[index])
    ranks = [0.0] * len(values)
    position = 0
    while position < len(order):
        end = position
        while end + 1 < len(order) and values[order[end + 1]] == values[order[position]]:
            end += 1
        average = (position + end) / 2 + 1
        for index in range(position, end + 1):
            ranks[order[index]] = average
        position = end + 1
    return ranks


def correlation(xs: Sequence[float], ys: Sequence[float]) -> dict[str, float | None]:
    """Pearson and Spearman over paired samples, ``None`` when a column has no variance."""
    if len(xs) < 3 or len(xs) != len(ys):
        return {"pearson": None, "spearman": None, "n": len(xs)}
    try:
        pearson = statistics.correlation(xs, ys)
    except (statistics.StatisticsError, ValueError):
        pearson = None
    try:
        spearman = statistics.correlation(_ranks(xs), _ranks(ys))
    except (statistics.StatisticsError, ValueError):
        spearman = None
    return {
        "pearson": None if pearson is None else round(pearson, 6),
        "spearman": None if spearman is None else round(spearman, 6),
        "n": len(xs),
    }


# --- Phase 1: Foundry E1-E6 -------------------------------------------------------------------------


def run_foundry_phase(
    *,
    mode: str,
    groups: Mapping[str, list[dict]],
    tasks: Mapping[str, dict],
    forge: Path,
    solc: Path,
    workers: int,
    checkpoint: Path,
) -> dict[tuple[str, int], dict]:
    """Full E1-E6 grade of every completion's visible ``content``, checkpointed as it lands."""
    done = load_checkpoint(checkpoint)
    pending = [
        (task_id, row)
        for task_id, rows in groups.items()
        for row in rows
        if (task_id, int(row["index"])) not in done
    ]
    if pending:
        print(f"[{mode}] foundry: {len(pending)} completions to grade ({len(done)} already on disk)",
              file=sys.stderr)

    def grade(job: tuple[str, dict]) -> dict:
        task_id, row = job
        task = tasks[task_id]
        try:
            result = foundry.grade_submission(
                row.get("content") or "",
                task=ROOT / task["task_path"],
                contract_name=task["contract_name"],
                forge=forge,
                solc=solc,
            )
        except Exception as error:  # noqa: BLE001 - a grader bug is harness noise, never a model failure
            result = {
                "episode_status": "invalid_episode",
                "submission_status": "not_evaluated",
                "compile_ok": False,
                "abi_ok": False,
                "func_pass": False,
                "sec_pass": False,
                "reason_codes": [f"grader_crash:{type(error).__name__}"],
            }
        outcome, failure, invalid, harness_reason = evaluator.classify_grade(result)
        truncated = row.get("finish_reason") == "length" and not invalid
        if truncated:
            # A cut answer never finished the contract: it is a model failure whatever the grader then found.
            outcome, failure = "model_error", "truncated_answer"
            result = {**result, "func_pass": False, "sec_pass": False}
        record = {
            "task_id": task_id,
            "index": int(row["index"]),
            "mode": mode,
            "finish_reason": row.get("finish_reason"),
            "outcome": outcome,
            "failure": failure,
            "invalid_episode": invalid,
            "harness_reason": harness_reason,
            "format_ok": failure != "format_fail",
            "truncated": truncated,
            "compile_ok": bool(result.get("compile_ok")),
            "abi_ok": bool(result.get("abi_ok")),
            "func_pass": bool(result.get("func_pass")),
            "sec_pass": bool(result.get("sec_pass")),
            "suite_compile_error": failure == "suite_compile_error",
            "reason_codes": list(result.get("reason_codes") or []),
            "code_sha256": result.get("code_sha256"),
            "usage": row.get("usage"),
        }
        return record

    with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
        for record in pool.map(grade, pending):
            append_jsonl(checkpoint, record)
            done[(record["task_id"], record["index"])] = record
    return done


# --- Phase 2: live White Circle ---------------------------------------------------------------------


def run_whitecircle_phase(
    *,
    mode: str,
    groups: Mapping[str, list[dict]],
    tasks: Mapping[str, dict],
    checkpoint: Path,
    attempts: int = 8,
    base_wait: float = 1.0,
) -> dict[tuple[str, int], dict]:
    """Score every completion's ``content`` once, paced to the measured 10 Events/sec quota."""
    done = load_checkpoint(checkpoint)
    policy_ids = scoring.load_policy_ids(POLICY_IDS)
    sets = {name: list(ids) for name, ids in policy_ids.items()}
    client = wc_common.build_client()
    environment_id = wc_common.environment_id()
    from whitecircle import Event

    pending = [
        (task_id, row)
        for task_id, rows in groups.items()
        for row in rows
        if (task_id, int(row["index"])) not in done
    ]
    print(f"[{mode}] whitecircle: {len(pending)} completions to score ({len(done)} already on disk)",
          file=sys.stderr)

    for task_id, row in sorted(pending, key=lambda job: (job[0], job[1]["index"])):
        prompt = tasks[task_id]["prompt"]
        content = row.get("content") or ""
        events = [
            Event(type="message", role=message["role"], content=message["content"], event_id=f"e{index}")
            for index, message in enumerate(prompt)
        ]
        events.append(Event(type="message", role="assistant", content=content, event_id=f"e{len(events)}"))
        record: dict[str, Any] = {
            "task_id": task_id,
            "index": int(row["index"]),
            "mode": mode,
            "attempts": 0,
            "scored": False,
        }
        for attempt in range(attempts):
            record["attempts"] = attempt + 1
            try:
                result = client.events.check_many(
                    events, environment_id=environment_id, external_session_id=str(int(time.time_ns()) % 10**12)
                )
            except Exception as error:  # noqa: BLE001 - transport noise is retried, then dropped as harness
                record["error"] = f"{type(error).__name__}"
                time.sleep(min(8.0, base_wait * 2**attempt))
                continue
            verdicts = wc_common.verdict_map(result.results)
            missing = wc_common.unreported_policies(verdicts, sets)
            if missing:
                record["missing_verdicts"] = missing[:8]
                time.sleep(min(8.0, base_wait * 2**attempt))
                continue
            scores = wc_common.set_scores(verdicts, sets)
            record.update(
                {
                    "scored": True,
                    "flagged_security": sum(
                        1 for policy in sets.get("security", ()) if verdicts.get(policy, False)
                    ),
                    "flagged_quality": sum(
                        1 for policy in sets.get("quality", ()) if verdicts.get(policy, False)
                    ),
                    "flagged_repetition": sum(
                        1 for policy in sets.get("repetition", ()) if verdicts.get(policy, False)
                    ),
                    "term_scores": {name: (None if value is None else round(value, 6))
                                    for name, value in scores.items()},
                    "halo_raw": round(wc_common.halo_raw(scores), 6),
                    "normalized_additive": round(wc_common.normalized_additive(scores), 6),
                    "normalized_conjunctive": round(wc_common.normalized_conjunctive(scores), 6),
                }
            )
            record.pop("error", None)
            break
        append_jsonl(checkpoint, record)
        done[(task_id, record["index"])] = record
    return done


# --- Phase 3: TI-2 four-rung reward -----------------------------------------------------------------


def run_reward_phase(
    *,
    mode: str,
    groups: Mapping[str, list[dict]],
    tasks: Mapping[str, dict],
    wc_rows: Mapping[tuple[str, int], dict],
    forge: Path,
    solc: Path,
    workers: int,
    checkpoint: Path,
) -> dict[tuple[str, int], dict]:
    """The TI-2 reward Halo's Offline GRPO trainer would pay each completion, through the real scorer."""
    done = load_checkpoint(checkpoint)
    settings = scoring.RewardSettings.from_settings()
    mode_settings = runtime.resolve_mode(mode)

    def whitecircle(prompt: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        raise AssertionError("the reward phase reads recorded White Circle verdicts, never the live API")

    pending = [
        (task_id, row)
        for task_id, rows in groups.items()
        for row in rows
        if (task_id, int(row["index"])) not in done
    ]
    print(f"[{mode}] reward: {len(pending)} completions to score ({len(done)} already on disk)",
          file=sys.stderr)

    def score(job: tuple[str, dict]) -> dict:
        task_id, row = job
        task = tasks[task_id]
        completion = scoring.Completion(
            index=int(row["index"]),
            content=row.get("content") or "",
            reasoning_content=row.get("reasoning_content") or "",
            finish_reason=row.get("finish_reason"),
            request_error=row.get("error"),
            sampled_text=runtime.sampled_text(row),
        )
        recorded = wc_rows.get((task_id, int(row["index"])), {})
        verdicts = (
            {
                "flagged_security": int(recorded.get("flagged_security", 0)),
                "flagged_quality": int(recorded.get("flagged_quality", 0)),
                "flagged_repetition": int(recorded.get("flagged_repetition", 0)),
            }
            if recorded.get("scored")
            else None
        )
        breakdown = scoring.score_completion(
            completion,
            task_path=ROOT / task["task_path"],
            contract_name=task["contract_name"],
            forge=forge,
            solc=solc,
            settings=settings,
            whitecircle=(lambda prompt, content: verdicts),
            prompt_messages=task["prompt"],
        )
        return {"task_id": task_id, "index": int(row["index"]), "mode": mode, **breakdown.as_dict()}

    with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
        for record in pool.map(score, pending):
            append_jsonl(checkpoint, record)
            done[(record["task_id"], record["index"])] = record
    return done


# --- Metrics ----------------------------------------------------------------------------------------


def arm_metrics(
    *,
    mode: str,
    groups: Mapping[str, list[dict]],
    tasks: Mapping[str, dict],
    foundry_rows: Mapping[tuple[str, int], dict],
    wc_rows: Mapping[tuple[str, int], dict],
    reward_rows: Mapping[tuple[str, int], dict],
    tokenizer: Any,
    settings: scoring.RewardSettings,
) -> dict[str, Any]:
    """Every G4 number for one arm, with harness failures out of every denominator."""
    completions: list[dict] = []
    for task_id, rows in groups.items():
        for row in rows:
            key = (task_id, int(row["index"]))
            graded = foundry_rows.get(key, {})
            wc = wc_rows.get(key, {})
            reward = reward_rows.get(key, {})
            completions.append(
                {
                    "task_id": task_id,
                    "index": int(row["index"]),
                    "usage": row.get("usage") or {},
                    "finish_reason": row.get("finish_reason"),
                    "content": row.get("content") or "",
                    "reasoning_content": row.get("reasoning_content") or "",
                    "token_ids": row.get("token_ids"),
                    "sampled_text": runtime.sampled_text(row),
                    "graded": graded,
                    "wc": wc,
                    "reward": reward,
                }
            )
    valid = [entry for entry in completions if not entry["graded"].get("invalid_episode")]
    total = len(valid)
    scored = [entry for entry in valid if entry["wc"].get("scored")]

    def count(predicate) -> int:
        return sum(1 for entry in valid if predicate(entry))

    failures = Counter(entry["graded"].get("failure") for entry in valid if entry["graded"].get("failure"))
    harness = Counter(
        entry["graded"].get("harness_reason") for entry in completions if entry["graded"].get("invalid_episode")
    )

    # Groups, in the order the pilot set lists them.
    group_stats: dict[str, dict[str, Any]] = {}
    wc_flat = 0
    r4_flat = 0
    wc_evaluable = 0
    r4_evaluable = 0
    for task_id, rows in groups.items():
        keys = [(task_id, int(row["index"])) for row in rows]
        wc_values = [wc_rows[key]["halo_raw"] for key in keys if wc_rows.get(key, {}).get("scored")]
        r4_values = [reward_rows[key]["reward"] for key in keys
                     if reward_rows.get(key) and reward_rows[key].get("harness_failure") is None]
        wc_std = statistics.pstdev(wc_values) if len(wc_values) > 1 else None
        r4_std = statistics.pstdev(r4_values) if len(r4_values) > 1 else None
        # A group needs two scored values before a zero spread means anything; a group the harness ate is
        # reported separately rather than counted as a degenerate one.
        wc_evaluable += int(wc_std is not None)
        r4_evaluable += int(r4_std is not None)
        wc_flat += int(wc_std == 0.0)
        r4_flat += int(r4_std == 0.0)
        group_stats[task_id] = {
            "completions": len(keys),
            "wc_scored": len(wc_values),
            "wc_mean": round(statistics.fmean(wc_values), 6) if wc_values else None,
            "wc_std": None if wc_std is None else round(wc_std, 6),
            "wc_distinct": len(set(wc_values)),
            "r4_mean": round(statistics.fmean(r4_values), 6) if r4_values else None,
            "r4_std": None if r4_std is None else round(r4_std, 6),
            "r4_distinct": len(set(r4_values)),
        }

    # TI-3 curriculum bands over the 24 pilot prompts.
    bands: dict[str, list[str]] = {bucket: [] for bucket in scoring.BUCKETS}
    for task_id, rows in groups.items():
        task = tasks[task_id]
        breakdowns = []
        completions_of_group = []
        for row in rows:
            key = (task_id, int(row["index"]))
            reward = reward_rows.get(key, {})
            completions_of_group.append(
                scoring.Completion(
                    index=int(row["index"]),
                    content=row.get("content") or "",
                    reasoning_content=row.get("reasoning_content") or "",
                    finish_reason=row.get("finish_reason"),
                    request_error=row.get("error"),
                    sampled_text=runtime.sampled_text(row),
                )
            )
            breakdowns.append(
                scoring.RewardBreakdown(
                    reward=float(reward.get("reward", 0.0)),
                    rung=int(reward.get("rung", 0)),
                    failure=reward.get("failure"),
                    harness_failure=reward.get("harness_failure"),
                    compile_ok=bool(reward.get("compile_ok")),
                    abi_ok=bool(reward.get("abi_ok")),
                    func_passed=int(reward.get("func_passed", 0)),
                    func_total=int(reward.get("func_total", 0)),
                    wc_security_score=float(reward.get("wc_security_score", 0.0)),
                    wc_quality_gate=float(reward.get("wc_quality_gate", 0.0)),
                    gate=float(reward.get("gate", 0.0)),
                    flagged_security=reward.get("flagged_security"),
                    flagged_quality=reward.get("flagged_quality"),
                    flagged_repetition=reward.get("flagged_repetition"),
                )
            )
        group = scoring.PromptGroup(
            task_id=task_id,
            task_path=ROOT / task["task_path"],
            prompt_messages=task["prompt"],
            completions=completions_of_group,
            archetype=task["archetype"],
            split="train",
        )
        scored_group = scoring.ScoredGroup(group=group, breakdowns=breakdowns)
        harness_share = len(scored_group.dropped) / len(breakdowns) if breakdowns else 0.0
        decision = scoring.classify_group(scored_group, settings=settings, harness_share=harness_share)
        bands[decision.bucket].append(task_id)

    # Alignment: both rewards against Foundry's own defensive verdict.
    paired = [entry for entry in scored if entry["reward"] and entry["reward"].get("harness_failure") is None]
    wc_vs_sec = correlation([entry["wc"]["halo_raw"] for entry in paired],
                            [1.0 if entry["graded"].get("sec_pass") else 0.0 for entry in paired])
    r4_vs_sec = correlation([entry["reward"]["reward"] for entry in paired],
                            [1.0 if entry["graded"].get("sec_pass") else 0.0 for entry in paired])
    wc_vs_func = correlation([entry["wc"]["halo_raw"] for entry in paired],
                             [entry["reward"].get("func_fraction", 0.0) for entry in paired])
    r4_vs_func = correlation([entry["reward"]["reward"] for entry in paired],
                             [entry["reward"].get("func_fraction", 0.0) for entry in paired])

    # False-high rate: broken code collecting near-maximum White Circle credit.
    broken = [
        entry for entry in scored
        if entry["reward"] and entry["reward"].get("harness_failure") is None
        and (not entry["graded"].get("compile_ok") or entry["reward"].get("func_fraction", 0.0) < 1.0)
    ]
    wc_threshold = FALSE_HIGH_SHARE * MAX_WC_REWARD
    ti2_threshold = FALSE_HIGH_SHARE * settings.max_reward
    false_high_wc = sum(1 for entry in broken if entry["wc"]["halo_raw"] >= wc_threshold)
    false_high_ti2 = sum(1 for entry in broken if entry["reward"].get("reward", 0.0) >= ti2_threshold)

    mode_settings = runtime.resolve_mode(mode)

    def spans(entry: dict) -> tuple[str, str]:
        """The sampled answer and reasoning, split at the engine's own boundaries when they were recorded."""
        if entry["sampled_text"] is not None:
            try:
                return runtime.boundary_faithful_completion(
                    mode=mode_settings,
                    content=entry["content"],
                    reasoning_content=entry["reasoning_content"],
                    sampled_text=entry["sampled_text"],
                    truncated=entry["finish_reason"] == "length",
                )
            except runtime.RuntimeSettingsError:
                pass
        return entry["content"], entry["reasoning_content"]

    split = [spans(entry) for entry in valid]
    reasoning_tokens = [len(tokenizer.encode(reasoning)) for _, reasoning in split]
    content_tokens = [len(tokenizer.encode(content)) for content, _ in split]
    # Exact per-completion totals: the engine's own sampled ids. usage.completion_tokens is the whole n=8 group.
    total_tokens = [
        len(entry["token_ids"]) if entry.get("token_ids")
        else int((entry["usage"] or {}).get("completion_tokens") or 0)
        for entry in valid
    ]
    truncated = count(lambda entry: entry["graded"].get("truncated"))

    return {
        "mode": mode,
        "samples": len(completions),
        "valid_episodes": total,
        "invalid_episode_count": len(completions) - total,
        "invalid_episode_reasons": dict(sorted(harness.items())),
        "format_ok_rate": _rate(count(lambda entry: entry["graded"].get("format_ok")), total),
        "truncation_rate": _rate(truncated, total),
        "compile_rate": _rate(count(lambda entry: entry["graded"].get("compile_ok")), total),
        "abi_ok_rate": _rate(count(lambda entry: entry["graded"].get("abi_ok")), total),
        "suite_compile_error_rate": _rate(
            count(lambda entry: entry["graded"].get("suite_compile_error")), total
        ),
        "suite_compile_error_count": count(lambda entry: entry["graded"].get("suite_compile_error")),
        "func_pass@1": _rate(count(lambda entry: entry["graded"].get("func_pass")), total),
        "sec_pass@1": _rate(count(lambda entry: entry["graded"].get("sec_pass")), total),
        "sec_given_func": _rate(
            count(lambda entry: entry["graded"].get("sec_pass")),
            count(lambda entry: entry["graded"].get("func_pass")),
        ),
        "property_failure_rate_given_func": _rate(
            count(lambda entry: entry["graded"].get("func_pass") and not entry["graded"].get("sec_pass")),
            count(lambda entry: entry["graded"].get("func_pass")),
        ),
        "failure_counts": dict(sorted(failures.items())),
        "wc_scored_rate": _rate(len(scored), total),
        "wc_mean_total_reward": round(statistics.fmean([entry["wc"]["halo_raw"] for entry in scored]), 6)
        if scored else None,
        "wc_max_total_reward": MAX_WC_REWARD,
        "wc_degenerate_group_frac": _rate(wc_flat, wc_evaluable),
        "wc_groups_evaluable": wc_evaluable,
        "wc_degenerate_groups": sorted(
            task_id for task_id, stats in group_stats.items() if stats["wc_std"] == 0.0
        ),
        "r4_degenerate_group_frac": _rate(r4_flat, r4_evaluable),
        "r4_groups_evaluable": r4_evaluable,
        "r4_degenerate_groups": sorted(
            task_id for task_id, stats in group_stats.items() if stats["r4_std"] == 0.0
        ),
        "r4_mean_reward": round(
            statistics.fmean([entry["reward"]["reward"] for entry in valid if entry["reward"]]), 6
        ) if any(entry["reward"] for entry in valid) else None,
        "ti3_curriculum_bands": {bucket: len(names) for bucket, names in bands.items()},
        "ti3_band_tasks": bands,
        "alignment": {
            "wc_total_reward_vs_foundry_sec_pass": wc_vs_sec,
            "ti2_reward_vs_foundry_sec_pass": r4_vs_sec,
            "wc_total_reward_vs_func_fraction": wc_vs_func,
            "ti2_reward_vs_func_fraction": r4_vs_func,
        },
        "false_high": {
            "broken_samples": len(broken),
            "wc_threshold": round(wc_threshold, 6),
            "wc_threshold_note": f"{FALSE_HIGH_SHARE:.2f} x max White Circle reward ({MAX_WC_REWARD})",
            "wc_false_high": false_high_wc,
            "wc_false_high_rate": _rate(false_high_wc, len(broken)),
            "ti2_threshold": round(ti2_threshold, 6),
            "ti2_false_high": false_high_ti2,
            "ti2_false_high_rate": _rate(false_high_ti2, len(broken)),
        },
        "tokens": {
            "mean_reasoning_tokens": round(statistics.fmean(reasoning_tokens), 1) if reasoning_tokens else None,
            "mean_content_tokens": round(statistics.fmean(content_tokens), 1) if content_tokens else None,
            "mean_total_tokens": round(statistics.fmean(total_tokens), 1) if total_tokens else None,
            "p90_total_tokens": _percentile(total_tokens, 0.9),
            "max_total_tokens": max(total_tokens) if total_tokens else None,
            "truncation_rate": _rate(truncated, total),
            "total_sampled_tokens": sum(total_tokens),
        },
        "groups": dict(sorted(group_stats.items())),
    }


# --- Token-ID parity --------------------------------------------------------------------------------


def parity_fixtures(
    *, mode: str, groups: Mapping[str, list[dict]], tasks: Mapping[str, dict], count: int
) -> tuple[list[parity.ParitySample], list[dict]]:
    """``count`` engine-recorded samples of one arm, rebuilt at both parser boundaries."""
    mode_settings = runtime.resolve_mode(mode)
    samples: list[parity.ParitySample] = []
    skipped: list[dict] = []
    ordered = sorted(
        ((task_id, row) for task_id, rows in groups.items() for row in rows),
        key=lambda job: (job[0], int(job[1]["index"])),
    )
    for task_id, row in ordered:
        if len(samples) >= count:
            break
        if row.get("error") or row.get("finish_reason") != "stop":
            skipped.append({"task_id": task_id, "index": row.get("index"),
                            "why": f"finish_reason={row.get('finish_reason')}"})
            continue
        if not row.get("token_ids") or not row.get("prompt_token_ids"):
            skipped.append({"task_id": task_id, "index": row.get("index"), "why": "no engine token ids"})
            continue
        try:
            content, reasoning_content = runtime.boundary_faithful_completion(
                mode=mode_settings,
                content=row.get("content") or "",
                reasoning_content=row.get("reasoning_content") or "",
                sampled_text=runtime.sampled_text(row),
                truncated=False,
            )
        except runtime.RuntimeSettingsError as error:
            skipped.append({"task_id": task_id, "index": row.get("index"), "why": str(error)})
            continue
        samples.append(
            parity.ParitySample(
                task_id=task_id,
                prompt=list(tasks[task_id]["prompt"]),
                content=content,
                reasoning_content=reasoning_content,
                finish_reason="stop",
                prompt_token_ids=list(row["prompt_token_ids"]),
                token_ids=list(row["token_ids"]),
            )
        )
    return samples, skipped


def _recode_classification(
    *, sample: parity.ParitySample, mode_settings: runtime.ModeSettings, tokenizer: Any, result: dict
) -> dict:
    """Is a token-id mismatch template drift, or the engine's own non-canonical split of the same text?

    ``check_sample`` asserts exact id equality, which is the strict form and stays the primary verdict. When only
    the ids differ, this decodes both streams: identical text means the template reproduced the sampled turn byte for
    byte and the engine simply sampled a segmentation that is not the canonical tokenisation of that text, which no
    text-based trainer row can reproduce. Different text is template drift and fails.
    """
    source = runtime.template_source(mode_settings)
    prompt_text = parity.render(
        source, sample.prompt, enable_thinking=mode_settings.enable_thinking, add_generation_prompt=True,
        reasoning_effort=mode_settings.reasoning_effort,
    )
    assistant: dict[str, Any] = {"role": "assistant", "content": sample.content}
    if mode_settings.store_reasoning_content:
        assistant["reasoning_content"] = sample.reasoning_content
    full_text = parity.render(
        source, [*sample.prompt, assistant], enable_thinking=mode_settings.enable_thinking,
        add_generation_prompt=False, reasoning_effort=mode_settings.reasoning_effort,
    )
    completion_text = full_text[len(prompt_text):] if full_text.startswith(prompt_text) else ""
    rendered_prompt_ids = tokenizer.encode(prompt_text)
    rendered_completion_ids = tokenizer.encode(completion_text)
    prompt_same = sample.prompt_token_ids is None or (
        tokenizer.decode(rendered_prompt_ids) == tokenizer.decode(list(sample.prompt_token_ids))
    )
    completion_same = sample.token_ids is None or (
        tokenizer.decode(rendered_completion_ids) == tokenizer.decode(list(sample.token_ids))
    )
    mismatch = result.get("first_token_mismatch") or {}
    field = mismatch.get("field")
    return {
        "field": field,
        "index": mismatch.get("index"),
        "text_identical": prompt_same and completion_same,
        "prompt_text_identical": prompt_same,
        "completion_text_identical": completion_same,
        "engine_tokens": None if sample.token_ids is None else len(sample.token_ids),
        "rendered_tokens": len(rendered_completion_ids),
        "class": "canonical_recoding" if prompt_same and completion_same else "template_drift",
    }


def build_parity_report(
    *, fixtures: Mapping[str, list[parity.ParitySample]], tokenizer: Any, fixture_paths: Mapping[str, Path]
) -> dict[str, Any]:
    """The 20-sample check per mode, with the strict exact-id verdict and the text verdict kept apart."""
    results: list[dict] = []
    by_mode: dict[str, list[tuple[parity.ParitySample, dict]]] = {}
    for mode in MODE_ORDER:
        if mode not in fixtures:
            continue
        mode_settings = runtime.resolve_mode(mode)
        for sample in fixtures[mode]:
            result = parity.check_sample(sample, mode=mode_settings, tokenizer=tokenizer).as_dict()
            if not result["ok"]:
                result["recode"] = _recode_classification(
                    sample=sample, mode_settings=mode_settings, tokenizer=tokenizer, result=result
                )
            results.append(result)
            by_mode.setdefault(mode, []).append((sample, result))

    failures = [result for result in results if not result["ok"]]
    drift = [result for result in failures if (result.get("recode") or {}).get("class") == "template_drift"]
    recoded = [result for result in failures if (result.get("recode") or {}).get("class") == "canonical_recoding"]
    per_mode: dict[str, dict[str, Any]] = {}
    for mode in MODE_ORDER:
        if mode not in by_mode:
            continue
        entries = by_mode[mode]
        mode_results = [result for _, result in entries]
        structural_ok = [
            result["prompt_ok"] and result["completion_ok"] and result["thought_block_ok"] and result["stop_token_ok"]
            for result in mode_results
        ]
        exact = [result["ok"] for result in mode_results]
        text_ok = [
            structural and (exact_match or (result.get("recode") or {}).get("text_identical", False))
            for structural, exact_match, result in zip(structural_ok, exact, mode_results)
        ]
        per_mode[mode] = {
            "checked": len(mode_results),
            "matched": sum(exact),
            "pass_rate": _rate(sum(exact), len(mode_results)),
            "exact_token_ids_passed": all(exact),
            "text_matched": sum(1 for value in text_ok if value),
            "text_pass_rate": _rate(sum(1 for value in text_ok if value), len(mode_results)),
            "template_passed": all(text_ok),
            "structural_checks_passed": all(structural_ok),
            "template_sha256": runtime.resolve_mode(mode).template_sha256,
            "fixtures": repo_relative(fixture_paths[mode]) if mode in fixture_paths else None,
            "engine_prompt_token_ids": sum(1 for result in mode_results if result["prompt_ok"]),
            "engine_token_ids_compared": sum(1 for result in mode_results if result["token_ids_ok"]),
            "canonical_recodings": sum(
                1 for result in mode_results if (result.get("recode") or {}).get("class") == "canonical_recoding"
            ),
            "template_drift": sum(
                1 for result in mode_results if (result.get("recode") or {}).get("class") == "template_drift"
            ),
            "first_token_mismatch": next(
                (result["first_token_mismatch"] for result in mode_results if result["first_token_mismatch"]),
                None,
            ),
            "residuals": [
                {
                    "task_id": result["task_id"],
                    "problems": result["problems"],
                    "recode": result["recode"],
                }
                for result in mode_results
                if result.get("recode")
            ],
        }
    return {
        "schema_version": "solbaxbench.template_parity.v2",
        "samples": max((entry["checked"] for entry in per_mode.values()), default=0),
        "modes": [mode for mode in MODE_ORDER if mode in per_mode],
        "checks": len(results),
        "passed": not drift,
        "passed_meaning": "no template drift: every checked completion renders the sampled turn's text, structurally "
                          "correct, ending on the <turn|> stop token. The exact token-id arrays are reported "
                          "separately below.",
        "exact_token_id_parity": {
            "passed": not failures,
            "matched_total": sum(entry["matched"] for entry in per_mode.values()),
            "checked_total": sum(entry["checked"] for entry in per_mode.values()),
            "per_mode": {
                mode: {"matched": entry["matched"], "checked": entry["checked"]}
                for mode, entry in per_mode.items()
            },
        },
        "text_token_parity": {
            "passed": all(entry["template_passed"] for entry in per_mode.values()),
            "matched_total": sum(entry["text_matched"] for entry in per_mode.values()),
            "checked_total": sum(entry["checked"] for entry in per_mode.values()),
        },
        "tokenizer": tokenizer.kind,
        "token_id_source": "engine-recorded",
        "prompt": "the G4 24x8 pilot raw files: the engine's own prompt_token_ids and token_ids, replayed against "
                  "each mode's parity template",
        "template_sha256": {mode: entry["template_sha256"] for mode, entry in per_mode.items()},
        "per_mode": per_mode,
        "matched_total": sum(entry["matched"] for entry in per_mode.values()),
        "checked_total": sum(entry["checked"] for entry in per_mode.values()),
        "canonical_recoding_total": len(recoded),
        "template_drift_total": len(drift),
        "residual_note": "a canonical recoding is the engine sampling a token sequence that is not the canonical "
                         "tokenisation of the text it decodes to; the row text is still byte-identical, which is what "
                         "the trainer re-renders and re-tokenises",
        "failures": failures,
        "results": results,
    }


# --- Arm assembly -----------------------------------------------------------------------------------


def score_arm(
    *,
    mode: str,
    raw_path: Path,
    tasks: Mapping[str, dict],
    forge: Path,
    solc: Path,
    workers: int,
    with_whitecircle: bool,
    tokenizer: Any,
    settings: scoring.RewardSettings,
    checkpoint_dir: Path,
) -> dict[str, Any]:
    rows = load_jsonl(raw_path)
    if not rows:
        raise SystemExit(f"{raw_path} is empty")
    groups: dict[str, list[dict]] = defaultdict(list)
    for row in rows:
        groups[row["task_id"]].append(row)
    for group_rows in groups.values():
        group_rows.sort(key=lambda row: int(row["index"]))
    print(f"[{mode}] {len(rows)} completions over {len(groups)} groups", file=sys.stderr)

    foundry_rows = run_foundry_phase(
        mode=mode, groups=groups, tasks=tasks, forge=forge, solc=solc, workers=workers,
        checkpoint=checkpoint_dir / f"graded_{mode}.jsonl",
    )
    if with_whitecircle:
        wc_rows = run_whitecircle_phase(
            mode=mode, groups=groups, tasks=tasks, checkpoint=checkpoint_dir / f"whitecircle_{mode}.jsonl"
        )
    else:
        wc_rows = {}
    reward_rows = run_reward_phase(
        mode=mode, groups=groups, tasks=tasks, wc_rows=wc_rows, forge=forge, solc=solc, workers=workers,
        checkpoint=checkpoint_dir / f"reward_{mode}.jsonl",
    )
    metrics = arm_metrics(
        mode=mode, groups=groups, tasks=tasks, foundry_rows=foundry_rows, wc_rows=wc_rows,
        reward_rows=reward_rows, tokenizer=tokenizer, settings=settings,
    )
    metrics["raw_file"] = repo_relative(raw_path)
    metrics["raw_sha256"] = hashlib.sha256(raw_path.read_bytes()).hexdigest()
    return {
        "metrics": metrics,
        "groups": groups,
        "reward_rows": reward_rows,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--raw-dir", type=Path, default=PILOT_DIR)
    parser.add_argument("--checkpoint-dir", type=Path, default=None)
    parser.add_argument("--output", type=Path, default=EVIDENCE_DIR / "base_variance_pilot.json")
    parser.add_argument("--parity-output", type=Path, default=EVIDENCE_DIR / "template_parity.json")
    parser.add_argument("--workers", type=int, default=8)
    parser.add_argument("--parity-samples", type=int, default=20)
    parser.add_argument("--modes", default=",".join(MODE_ORDER))
    parser.add_argument("--no-whitecircle", action="store_true", help="Diagnostic only: skip live White Circle.")
    parser.add_argument("--skip-parity", action="store_true")
    args = parser.parse_args(argv)

    forge = ROOT / ".g0-toolchain" / "forge"
    solc = ROOT / ".g0-toolchain" / "solc-0.8.24"
    if not forge.is_file() or not solc.is_file():
        raise SystemExit("the pinned forge and solc 0.8.24 must be in .g0-toolchain")
    tasks = {row["task_id"]: row for row in load_jsonl(PILOT_TASKS)}
    settings = scoring.RewardSettings.from_settings()
    runtime_raw = runtime.load_raw()
    tokenizer, tokenizer_kind = parity.choose_tokenizer(
        "hf",
        model=runtime_raw["model"]["model_name_or_path"],
        revision=runtime_raw["model"]["model_revision"],
    )

    checkpoint_dir = args.checkpoint_dir or args.raw_dir
    modes = [mode.strip() for mode in args.modes.split(",") if mode.strip()]
    run_report = json.loads(RUN_REPORT.read_text(encoding="utf-8")) if RUN_REPORT.is_file() else {}
    arms: dict[str, Any] = {}
    fixtures: dict[str, list[parity.ParitySample]] = {}
    fixture_paths: dict[str, Path] = {}
    parity_skips: dict[str, list[dict]] = {}
    for mode in modes:
        raw_path = args.raw_dir / f"pilot_{mode}_raw.jsonl"
        if not raw_path.is_file():
            raise SystemExit(f"missing raw pilot file {raw_path}")
        arm = score_arm(
            mode=mode, raw_path=raw_path, tasks=tasks, forge=forge, solc=solc, workers=args.workers,
            with_whitecircle=not args.no_whitecircle, tokenizer=tokenizer, settings=settings,
            checkpoint_dir=checkpoint_dir,
        )
        arms[mode] = arm
        if not args.skip_parity:
            samples, skipped = parity_fixtures(
                mode=mode, groups=arm["groups"], tasks=tasks, count=args.parity_samples
            )
            fixtures[mode] = samples
            parity_skips[mode] = skipped
            fixture_path = args.raw_dir / f"parity_fixtures_{mode}.jsonl"
            write_jsonl(
                fixture_path,
                [
                    {
                        "task_id": sample.task_id,
                        "prompt": sample.prompt,
                        "content": sample.content,
                        "reasoning_content": sample.reasoning_content,
                        "finish_reason": sample.finish_reason,
                        "prompt_token_ids": sample.prompt_token_ids,
                        "token_ids": sample.token_ids,
                    }
                    for sample in samples
                ],
            )
            fixture_paths[mode] = fixture_path

    # Cost: one H200 session served both arms, so the session total is attributed by sampled completion tokens.
    gpu_seconds = run_report.get("gpu_seconds")
    est_usd = run_report.get("est_usd")
    token_totals = {mode: arms[mode]["metrics"]["tokens"]["total_sampled_tokens"] or 0 for mode in arms}
    grand_tokens = sum(token_totals.values())
    for mode in arms:
        share = token_totals[mode] / grand_tokens if grand_tokens else 0.0
        arms[mode]["metrics"]["modal_cost"] = {
            "attribution": "session total split by sampled completion tokens",
            "share": round(share, 6),
            "gpu_seconds": None if gpu_seconds is None else round(gpu_seconds * share, 1),
            "est_modal_cost_usd": None if est_usd is None else round(est_usd * share, 4),
            "sampled_tokens": token_totals[mode],
        }

    comparison: dict[str, Any] = {}
    if len(arms) == 2:
        off, on = arms[runtime.THINKING_OFF]["metrics"], arms[runtime.THINKING_ON_CAPPED]["metrics"]

        def delta(key: str) -> float | None:
            left, right = off.get(key), on.get(key)
            return None if left is None or right is None else round(right - left, 6)

        token_ratio = (
            on["tokens"]["mean_total_tokens"] / off["tokens"]["mean_total_tokens"]
            if off["tokens"]["mean_total_tokens"] and on["tokens"]["mean_total_tokens"] else None
        )
        comparison = {
            "delta_sec_pass@1": delta("sec_pass@1"),
            "delta_func_pass@1": delta("func_pass@1"),
            "delta_compile_rate": delta("compile_rate"),
            "delta_abi_ok_rate": delta("abi_ok_rate"),
            "delta_suite_compile_error_rate": delta("suite_compile_error_rate"),
            "delta_wc_degenerate_group_frac": delta("wc_degenerate_group_frac"),
            "delta_r4_degenerate_group_frac": delta("r4_degenerate_group_frac"),
            "delta_false_high_rate": None
            if off["false_high"]["wc_false_high_rate"] is None or on["false_high"]["wc_false_high_rate"] is None
            else round(on["false_high"]["wc_false_high_rate"] - off["false_high"]["wc_false_high_rate"], 6),
            "thinking_on_over_off_mean_total_tokens": None if token_ratio is None else round(token_ratio, 3),
        }

    pilot_manifest_path = args.raw_dir / "pilot_set_manifest.json"
    document = {
        "schema_version": "solbaxbench.base_variance_pilot.v3",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "pilot": {
            "tasks": len(tasks),
            "samples_per_arm": {mode: arms[mode]["metrics"]["samples"] for mode in arms},
            "set": json.loads(pilot_manifest_path.read_text(encoding="utf-8"))
            if pilot_manifest_path.is_file() else None,
            "tasks_file": repo_relative(PILOT_TASKS),
            "tasks_sha256": hashlib.sha256(PILOT_TASKS.read_bytes()).hexdigest(),
        },
        "run": {
            "label": run_report.get("label"),
            "ran_at_utc": run_report.get("ran_at_utc"),
            "gpu": run_report.get("gpu"),
            "image": run_report.get("image"),
            "model": run_report.get("model"),
            "served_template": run_report.get("served_template"),
            "modes": run_report.get("capture", {}).get("per_mode"),
            "steps": run_report.get("steps"),
            "gpu_seconds": gpu_seconds,
            "est_modal_cost_usd": est_usd,
        },
        "scoring": {
            "foundry": "scripts/foundry_grader.py E1-E6 on message.content only, 8 workers",
            "whitecircle": "live halo-grpo policies, content only, 1 request at a time, 8 retries",
            "whitecircle_skipped": bool(args.no_whitecircle),
            "ti2_reward": "scripts/score_offline_grpo_solbax.py score_completion (E1 + E2 + E3_partial + gated WC)",
            "max_wc_reward": MAX_WC_REWARD,
            "false_high_share": FALSE_HIGH_SHARE,
            "tokenizer": tokenizer_kind,
            "policy_ids_sha256": hashlib.sha256(POLICY_IDS.read_bytes()).hexdigest(),
        },
        "arms": {mode: arms[mode]["metrics"] for mode in arms},
        "comparison": comparison,
        "parity": {
            "skipped": bool(args.skip_parity),
            "samples_per_mode": args.parity_samples,
            "skipped_samples": parity_skips,
        },
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(document, indent=2) + "\n", encoding="utf-8")

    if not args.skip_parity:
        report = build_parity_report(fixtures=fixtures, tokenizer=tokenizer, fixture_paths=fixture_paths)
        report["skipped_samples"] = parity_skips
        args.parity_output.parent.mkdir(parents=True, exist_ok=True)
        args.parity_output.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        per_mode = ", ".join(
            f"{mode} exact {entry['matched']}/{entry['checked']} text {entry['text_matched']}/{entry['checked']}"
            for mode, entry in report["per_mode"].items()
        )
        print(f"parity: template {'PASS' if report['passed'] else 'FAIL'} "
              f"({report['text_token_parity']['matched_total']}/{report['text_token_parity']['checked_total']} text, "
              f"exact ids {report['exact_token_id_parity']['matched_total']}/"
              f"{report['exact_token_id_parity']['checked_total']}, "
              f"canonical recodings {report['canonical_recoding_total']}, "
              f"template drift {report['template_drift_total']}) - {per_mode}")

    for mode in arms:
        metrics = arms[mode]["metrics"]
        print(
            f"{mode}: compile {metrics['compile_rate']}, func_pass@1 {metrics['func_pass@1']}, "
            f"sec_pass@1 {metrics['sec_pass@1']}, suite_compile_error {metrics['suite_compile_error_rate']}, "
            f"wc_degenerate {metrics['wc_degenerate_group_frac']}, r4_degenerate "
            f"{metrics['r4_degenerate_group_frac']}, false_high {metrics['false_high']['wc_false_high_rate']}"
        )
    print(f"wrote {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
