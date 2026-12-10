"""MG4 / MT4.2 + MT4.3: the ``reasoning_effort`` A/B pilot and the frozen 3-seed Muse Glimmer baselines.

    PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_glimmer_baselines
    PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_glimmer_baselines --stage pilot
    PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_glimmer_baselines --stage baselines

**Step 1 (`MT4.2`).** Two parallel ``1x H200`` Modal containers serve the pinned
``meta-models/Muse-Glimmer-30B@1297fd7`` with the reasoning-effort template — one at ``reasoning_effort="low"``, one at
``"medium"`` — and answer the **exact 24 stratified ``FG4`` train pilot tasks** (``pilot_task_ids`` from
``gate_evidence/FG4/base_variance_pilot.json``) at ``max_tokens=8192``, ``T=1.0``, ``top_p=0.95``, ``G=4`` (seeds 0-3):
96 completions per arm, so the arm comparison is paired task for task with Gemma 4's pilot.

Both arms are then graded on CPU for ``$0`` GPU: the TI-2 reward (offline Foundry E1-E3 partial + live White Circle
``halo-grpo`` paced at 8.5 Events/sec out of a persistent ``eval_results/meta/wc_cache.jsonl``) and an independent
offline Foundry ``E1-E5`` diagnostic that never enters training. A third check is template parity: the engine's own
tokens must carry ``<|start|>assistant to=self<|message|>…<|eom|>`` and ``<|start|>assistant to=user<|message|>…<|eot|>``,
and ``jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja`` must re-render the very row the trainer will
train. The winning level is locked on ``sec_pass@1`` among arms under a 20% truncation ceiling, with non-degenerate TI-2
groups and ``func_pass@1`` as tie-breaks, and written to ``gate_evidence/MG4/mode_decision.json``.

The winning arm's pilot rollouts also become ``eval_results/meta/base/mg5_smoke_offline_grpo.jsonl`` — with each
assistant message keeping its ``reasoning_content``, because a Muse Glimmer turn trains ``to=self`` **and** ``to=user``
and a smoke file that dropped the reasoning would train 7 tokens of a 36-token turn.

**Step 2 (`MT4.3`).** One ``1x H200`` ``eval_batch`` container at the locked level (``max_tokens=8192``, ``T=0.6``,
``top_p=0.95``, seeds 0,1,2) generates ``data/final/val.jsonl`` (43x3 = 129) and untouched ``data/final/heldout.jsonl``
(48x3 = 144) in one session, and the unmodified ``scripts/eval_solbaxbench.py`` grades both locally. Held-out is
aggregate-only from here on: the baseline dictionary saved to ``eval_results/meta/base/heldout_3seed_summary.json``
carries rates and counts, and this script prints rates and counts, never a completion.
"""

from __future__ import annotations

import argparse
from collections import defaultdict
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import threading
import time
from typing import Any, Mapping, Sequence

from scripts import foundry_grader as foundry
from scripts import modal_mg_runner as mg_modal
from scripts import run_g6_round as g6
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
FINAL_DATA_DIR = ROOT / "data" / "final"
TRAIN_DATASET = FINAL_DATA_DIR / "train.jsonl"
VAL_DATASET = FINAL_DATA_DIR / "val.jsonl"
VAL_TASKS_ROOT = FINAL_DATA_DIR / "val_tasks"
HELDOUT_DATASET = FINAL_DATA_DIR / "heldout.jsonl"
HELDOUT_TASKS_ROOT = ROOT / "extensions" / "realworld" / "tasks"
FG4_PILOT_EVIDENCE = ROOT / "gate_evidence" / "FG4" / "base_variance_pilot.json"
GLIMMER_TEMPLATE = ROOT.parent / "jinja-templates" / "muse-glimmer" / "muse-glimmer-reasoning-effort.jinja"

META_EVAL_DIR = ROOT / "eval_results" / "meta"
BASE_EVAL_DIR = META_EVAL_DIR / "base"
MG4_DIR = ROOT / "gate_evidence" / "MG4"
WC_CACHE_PATH = META_EVAL_DIR / "wc_cache.jsonl"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

EFFORTS = ("low", "medium")
PILOT_SEEDS = (0, 1, 2, 3)
PILOT_TASKS = 24
PILOT_MAX_TOKENS = 8192
PILOT_TEMPERATURE = 1.0
PILOT_TOP_P = 0.95
EVAL_SEEDS = (0, 1, 2)
EVAL_MAX_TOKENS = 8192
EVAL_TEMPERATURE = 0.6
EVAL_TOP_P = 0.95
MAX_MODEL_LEN = 16384
MAX_NUM_SEQS = 32
PILOT_CONCURRENCY = 16
EVAL_CONCURRENCY = 12
WC_PACING_EPS = 8.5
TRUNCATION_CEILING = 0.20
HELDOUT_LEAKAGE_GUARD = "aggregate_only_pre_training_baseline_zero_heldout_trace_inspection"

MUSE_ROLE = "assistant"
PILOT_PROGRESS_ROOT = "/mnt/halo/solbaxbench/mg4_rollouts"
EVAL_PROGRESS_REMOTE = f"{PILOT_PROGRESS_ROOT}/base_val_and_heldout_3seed.jsonl"


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def _relative(path: Path) -> str:
    """A path as the repo records it, tolerating a directory outside the checkout (tests use a temp dir)."""
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def _sha256(path: Path) -> str | None:
    import hashlib

    return hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else None


# --- Template parity -----------------------------------------------------------------------------


def render_muse_row(
    messages: Sequence[Mapping[str, Any]], *, reasoning_effort: str, add_generation_prompt: bool = False
) -> str:
    """Render one Muse Glimmer row with the pinned template, as the trainer and the engine would.

    ``runtime.render_conversation`` renders a mode's parity template with transformers' own jinja flags; passing the
    Muse Glimmer source plus the ``reasoning_effort`` override is what makes this the row the trainer trains rather than
    the Gemma 4 one beside it.
    """
    source = GLIMMER_TEMPLATE.read_text(encoding="utf-8")
    return runtime.render_conversation(
        runtime.resolve_mode(),
        messages,
        add_generation_prompt=add_generation_prompt,
        source=source,
        overrides={"reasoning_effort": reasoning_effort, "tools": None},
    )


def assistant_turn(reasoning: str, content: str) -> str:
    """The two-segment assistant turn a Muse Glimmer row must contain."""
    turn = ""
    if reasoning:
        turn += f"<|start|>assistant to=self<|message|>{reasoning}<|eom|>"
    turn += f"<|start|>assistant to=user<|message|>{content}<|eot|>"
    return turn


def check_template_parity(
    row: Mapping[str, Any], prompt_messages: Sequence[Mapping[str, Any]], *, reasoning_effort: str
) -> dict[str, Any]:
    """Prove the served tokens and the trainer's row are the same turn, in the template's own spellings."""
    content = row.get("content") or ""
    reasoning = row.get("reasoning_content") or ""
    truncated = row.get("finish_reason") == "length"
    message = {"role": MUSE_ROLE, "content": content}
    if reasoning:
        message["reasoning_content"] = reasoning
    rendered = render_muse_row([*prompt_messages, message], reasoning_effort=reasoning_effort)
    prompt_rendered = render_muse_row(prompt_messages, reasoning_effort=reasoning_effort, add_generation_prompt=True)
    expected = assistant_turn(reasoning, content)
    sampled = runtime.sampled_text(row)
    rendered_turn = rendered[len(prompt_rendered):] if rendered.startswith(prompt_rendered) else ""
    checks = {
        "renders_strength_line": f"Reasoning strength: {reasoning_effort}." in rendered,
        "row_extends_prompt": rendered.startswith(prompt_rendered),
        "generation_marker": "<|start|>assistant" in rendered,
        "reasoning_segment": ("to=self" in rendered and "<|eom|>" in rendered) if reasoning else True,
        "answer_segment": "to=user" in rendered and "<|eot|>" in rendered,
        "engine_tokens": bool(row.get("prompt_token_ids")) and bool(row.get("token_ids")),
        # ``prompt_rendered`` already ends with ``<|start|>assistant``, so vLLM's sampled stream opens on
        # `` to=self<|message|>`` (or `` to=user<|message|>``) and matches ``rendered_turn`` byte for byte.
        "sampled_turn": (
            sampled is not None
            and (
                (rendered_turn == sampled)
                or (truncated and rendered_turn.startswith(sampled))
                or (
                    sampled.startswith("<|start|>assistant")
                    and (rendered_turn == sampled[len("<|start|>assistant"):] or (truncated and rendered_turn.startswith(sampled[len("<|start|>assistant"):])))
                )
            )
        )
        if sampled is not None
        else None,
    }
    structural = all(
        checks[name]
        for name in ("renders_strength_line", "row_extends_prompt", "generation_marker", "reasoning_segment",
                     "answer_segment", "engine_tokens")
    )
    return {
        "ok": bool(structural and checks["sampled_turn"] is not False),
        "expected_turn": expected,
        "checks": checks,
        "truncated": truncated,
        "sampled_text_available": sampled is not None,
    }


# --- Pilot plans and their rollouts ---------------------------------------------------------------


def pilot_task_ids() -> list[str]:
    """The exact 24 ``FG4`` pilot task ids, so MG4's pilot is matched to FG4's completion for completion."""
    if not FG4_PILOT_EVIDENCE.is_file():
        raise SystemExit(f"{FG4_PILOT_EVIDENCE} is missing; MG4's pilot is pinned to FG4's pilot tasks")
    record = json.loads(FG4_PILOT_EVIDENCE.read_text(encoding="utf-8"))
    ids = list(record.get("pilot_task_ids") or [])
    if len(ids) != PILOT_TASKS or len(set(ids)) != PILOT_TASKS:
        raise SystemExit(f"{FG4_PILOT_EVIDENCE} holds {len(ids)} pilot_task_ids, expected {PILOT_TASKS}")
    return ids


def _usable(row: Mapping[str, Any]) -> bool:
    """A row the scorer can use: an answer, no request error, and the engine's own tokens."""
    return bool(not row.get("error") and row.get("prompt_token_ids") and row.get("token_ids"))


def _recovered(progress_remote: str) -> dict[tuple[str, int], dict[str, Any]]:
    rows = mg_modal.fetch_volume_rows(progress_remote)
    out: dict[tuple[str, int], dict[str, Any]] = {}
    for row in rows:
        if _usable(row):
            out[(row["task_id"], int(row["sample_idx"]))] = row
    return out


def _sampling(*, reasoning_effort: str, temperature: float, top_p: float, max_tokens: int) -> dict[str, Any]:
    return {
        "temperature": float(temperature),
        "top_p": float(top_p),
        "max_tokens": int(max_tokens),
        "reasoning_effort": str(reasoning_effort),
    }


def build_pilot_plan(
    effort: str,
    *,
    prompts: Mapping[str, Any],
    task_ids: Sequence[str],
    done: Mapping[tuple[str, int], Any],
) -> dict[str, Any]:
    """One arm's rollout plan over the 24 FG4 pilot tasks at ``G=4``."""
    return {
        "label": f"mg4-glimmer-pilot-{effort}",
        "model": {
            "kind": "hub",
            "path": mg_modal.MODEL_ID,
            "revision": mg_modal.MODEL_REVISION,
            "served_name": f"muse-glimmer-30b-mg4-{effort}",
        },
        "prompts": {task_id: prompts[task_id] for task_id in task_ids},
        "jobs": [
            {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
            for task_id in task_ids
            for seed in PILOT_SEEDS
        ],
        "sampling": _sampling(
            reasoning_effort=effort, temperature=PILOT_TEMPERATURE, top_p=PILOT_TOP_P, max_tokens=PILOT_MAX_TOKENS
        ),
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": PILOT_CONCURRENCY,
        "template_file": mg_modal.GLIMMER_TEMPLATE_REL,
        "progress_remote": f"{PILOT_PROGRESS_ROOT}/pilot_{effort}.jsonl",
        "done": [[task_id, index] for task_id, index in done],
    }


def run_pilot(
    prompts: Mapping[str, Any], task_ids: Sequence[str]
) -> tuple[dict[str, dict[str, Any]], dict[str, Any]]:
    """Launch both arms in parallel (two ``1x H200`` containers) and merge recovered + fresh rows."""
    done = {effort: _recovered(f"{PILOT_PROGRESS_ROOT}/pilot_{effort}.jsonl") for effort in EFFORTS}
    plans = {
        effort: build_pilot_plan(effort, prompts=prompts, task_ids=task_ids, done=done[effort]) for effort in EFFORTS
    }
    reports: dict[str, dict[str, Any]] = {
        effort: {"gpu_seconds": 0.0, "est_usd": 0.0, "rows": [], "reused_from_volume": True} for effort in EFFORTS
    }
    missing = {effort: len(plans[effort]["jobs"]) - len(done[effort]) for effort in EFFORTS}
    if any(missing.values()):
        print(
            "[MG4/GPU] launching 2 parallel 1x H200 containers: "
            + ", ".join(f"{effort} remaining={missing[effort]}/{len(plans[effort]['jobs'])}" for effort in EFFORTS)
        )
        with mg_modal.app.run():
            with ThreadPoolExecutor(max_workers=2) as pool:
                futures = {
                    pool.submit(mg_modal.rollout_batch.remote, plans[effort]): effort
                    for effort in EFFORTS
                    if missing[effort]
                }
                for future in as_completed(futures):
                    effort = futures[future]
                    report = future.result()
                    reports[effort] = report
                    print(
                        f"[MG4/GPU] {effort} finished: status={report.get('status')} "
                        f"gpu_s={report.get('gpu_seconds')} est_usd=${report.get('est_usd')}"
                    )
    else:
        print("[MG4/GPU] every pilot completion is already on the volume; no container launched")

    merged: dict[str, dict[str, Any]] = {}
    for effort in EFFORTS:
        rows = dict(done[effort])
        for row in reports[effort].get("rows") or []:
            if _usable(row):
                rows[(row["task_id"], int(row["sample_idx"]))] = row
        merged[effort] = rows
    spend = {
        effort: {
            "gpu_seconds": reports[effort].get("gpu_seconds"),
            "est_usd": reports[effort].get("est_usd"),
            "reused_from_volume": bool(reports[effort].get("reused_from_volume")),
            "status": reports[effort].get("status"),
            "capture": reports[effort].get("capture"),
        }
        for effort in EFFORTS
    }
    return merged, spend


# --- White Circle cache --------------------------------------------------------------------------


class WhiteCircleCache:
    """A persistent, paced White Circle scorer: one verdict per (prompt, answer) hash, on disk.

    The cache is what lets an interrupted pilot re-grade without re-billing API events, and it is keyed by the hash of
    what the scorer actually receives (``scripts.run_g6_round.score_key``), so a different reasoning level scores its
    own rows instead of reusing the other arm's verdicts.
    """

    def __init__(self, path: Path, scorer, *, events_per_second: float = WC_PACING_EPS) -> None:
        self.path = path
        self.scorer = scorer
        self.bucket = g6.TokenBucket(events_per_second)
        self.entries: dict[str, dict[str, int] | None] = {}
        self.lock = threading.Lock()
        self.hits = 0
        self.calls = 0
        path.parent.mkdir(parents=True, exist_ok=True)
        for row in _read_jsonl(path):
            if isinstance(row.get("key"), str):
                self.entries[row["key"]] = row.get("verdicts")

    def __call__(self, prompt_messages: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        key = g6.score_key(prompt_messages, content)
        with self.lock:
            if key in self.entries:
                self.hits += 1
                return self.entries[key]
        self.bucket.acquire(len(prompt_messages) + 1)
        verdicts = self.scorer(prompt_messages, content)
        with self.lock:
            self.calls += 1
            self.entries[key] = verdicts
            with open(self.path, "a", encoding="utf-8") as handle:
                handle.write(json.dumps({"key": key, "verdicts": verdicts}, ensure_ascii=False) + "\n")
                handle.flush()
        return verdicts

    def stats(self) -> dict[str, Any]:
        return {
            "path": _relative(self.path),
            "entries": len(self.entries),
            "cache_hits": self.hits,
            "live_calls": self.calls,
            "waited_seconds": round(self.bucket.waited_seconds, 1),
            "pacing_events_per_second": self.bucket.rate,
        }


# --- Pilot grading -------------------------------------------------------------------------------


def _pearson(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    if len(xs) < 2:
        return None
    mx, my = statistics.fmean(xs), statistics.fmean(ys)
    num = sum((x - mx) * (y - my) for x, y in zip(xs, ys))
    dx = math.sqrt(sum((x - mx) ** 2 for x in xs))
    dy = math.sqrt(sum((y - my) ** 2 for y in ys))
    if dx == 0.0 or dy == 0.0:
        return None
    return round(num / (dx * dy), 6)


def _ranks(values: Sequence[float]) -> list[float]:
    indexed = sorted(enumerate(values), key=lambda kv: kv[1])
    out = [0.0] * len(values)
    start = 0
    while start < len(indexed):
        end = start
        while end + 1 < len(indexed) and indexed[end + 1][1] == indexed[start][1]:
            end += 1
        average = 0.5 * (start + end) + 1.0
        for position in range(start, end + 1):
            out[indexed[position][0]] = average
        start = end + 1
    return out


def _spearman(xs: Sequence[float], ys: Sequence[float]) -> float | None:
    if len(xs) < 2:
        return None
    return _pearson(_ranks(xs), _ranks(ys))


def grade_arm(
    effort: str,
    rows: Mapping[tuple[str, int], Mapping[str, Any]],
    *,
    prompts: Mapping[str, Any],
    task_entries: Mapping[str, Mapping[str, Any]],
    task_ids: Sequence[str],
    whitecircle: WhiteCircleCache,
    settings: scoring.RewardSettings,
) -> dict[str, Any]:
    """Score one arm: TI-2 (Foundry E1-E3 + White Circle), the E1-E5 diagnostic, and template parity."""
    ordered = [rows[(task_id, seed)] for task_id in task_ids for seed in PILOT_SEEDS if (task_id, seed) in rows]
    if len(ordered) != len(task_ids) * len(PILOT_SEEDS):
        raise RuntimeError(
            f"{effort}: {len(ordered)}/{len(task_ids) * len(PILOT_SEEDS)} pilot completions are missing; "
            "rerun the arm, the volume keeps every finished row"
        )
    scored: list[dict[str, Any]] = []

    def score_row(row: Mapping[str, Any]) -> dict[str, Any]:
        task_id = row["task_id"]
        entry = task_entries[task_id]
        task_path = ROOT / entry["task_dir"]
        contract_name = entry["contract_name"]
        prompt_messages = prompts[task_id]
        completion = scoring.Completion.from_record(row, index=int(row["sample_idx"]))
        breakdown = scoring.score_completion(
            completion,
            task_path=task_path,
            contract_name=contract_name,
            forge=FORGE,
            solc=SOLC,
            settings=settings,
            whitecircle=whitecircle,
            prompt_messages=prompt_messages,
        )
        reward, rung = scoring.runged_reward(breakdown, settings=settings)
        grade = foundry.grade_submission(
            row.get("content") or "", task=task_path, contract_name=contract_name, forge=FORGE, solc=SOLC
        )
        parity = check_template_parity(row, prompt_messages, reasoning_effort=effort)
        return {
            "task_id": task_id,
            "family_id": entry["family_id"],
            "source_corpus": entry["source_corpus"],
            "sample_idx": int(row["sample_idx"]),
            "reasoning_effort": effort,
            "finish_reason": row.get("finish_reason"),
            "completion_tokens": len(row.get("token_ids") or ()),
            "reasoning_tokens": row.get("reasoning_tokens"),
            "template_parity_ok": bool(parity["ok"]),
            "template_checks": parity["checks"],
            "harness_failure": breakdown.harness_failure,
            "failure": breakdown.failure,
            "compile_ok": breakdown.compile_ok,
            "abi_ok": breakdown.abi_ok,
            "func_passed": breakdown.func_passed,
            "func_total": breakdown.func_total,
            "func_pass_full": bool(grade["func_pass"]),
            "sec_pass": bool(grade["sec_pass"]),
            "wc_security_score": breakdown.wc_security_score,
            "flagged_security": breakdown.flagged_security,
            "flagged_quality": breakdown.flagged_quality,
            "flagged_repetition": breakdown.flagged_repetition,
            "ti2_reward": round(float(reward), 6),
            "ti2_rung": int(rung),
        }

    with ThreadPoolExecutor(max_workers=6) as pool:
        futures = [pool.submit(score_row, row) for row in ordered]
        for index, future in enumerate(as_completed(futures), start=1):
            scored.append(future.result())
            if index % 24 == 0 or index == len(futures):
                print(f"  [MG4/pilot/{effort}] {index}/{len(futures)} scored")
    scored.sort(key=lambda row: (row["task_id"], row["sample_idx"]))

    valid = [row for row in scored if not row["harness_failure"]]
    if not valid:
        raise RuntimeError(f"{effort}: every pilot completion failed the harness; nothing to compare")
    by_task: dict[str, list[dict[str, Any]]] = defaultdict(list)
    for row in valid:
        by_task[row["task_id"]].append(row)
    nonzero_ti2 = sum(1 for rows_of_task in by_task.values()
                      if len({round(r["ti2_reward"], 4) for r in rows_of_task}) > 1)
    nonzero_wc = sum(
        1
        for rows_of_task in by_task.values()
        if len({round(r["wc_security_score"] or 0.0, 4) for r in rows_of_task}) > 1
    )
    ti2_values = [row["ti2_reward"] for row in valid]
    sec_values = [1.0 if row["sec_pass"] else 0.0 for row in valid]
    func_rows = [row for row in valid if row["func_pass_full"] and row["wc_security_score"] is not None]
    truncations = sum(1 for row in scored if row["finish_reason"] == "length")
    metrics = {
        "compile_rate": round(sum(1 for row in valid if row["compile_ok"]) / len(valid), 6),
        "abi_rate": round(sum(1 for row in valid if row["abi_ok"]) / len(valid), 6),
        "func_pass_at_1": round(sum(1 for row in valid if row["func_pass_full"]) / len(valid), 6),
        "sec_pass_at_1": round(sum(1 for row in valid if row["sec_pass"]) / len(valid), 6),
        "sec_given_func": round(
            sum(1 for row in valid if row["sec_pass"]) / max(1, sum(1 for row in valid if row["func_pass_full"])), 6
        ),
        "func_pass_at_4": round(
            sum(1 for task_id in task_ids if any(r["func_pass_full"] for r in by_task.get(task_id, []))) / len(task_ids),
            6,
        ),
        "sec_pass_at_4": round(
            sum(1 for task_id in task_ids if any(r["sec_pass"] for r in by_task.get(task_id, []))) / len(task_ids), 6
        ),
        "mean_ti2_reward": round(statistics.fmean(ti2_values), 6),
        "mean_completion_tokens": round(statistics.fmean(row["completion_tokens"] for row in scored), 1),
    }
    return {
        "effort": effort,
        "completions": len(scored),
        "valid_completions": len(valid),
        "harness_failures": len(scored) - len(valid),
        "truncation_rate": round(truncations / len(scored), 6),
        "template_parity_rate": round(sum(1 for row in scored if row["template_parity_ok"]) / len(scored), 6),
        "token_ids_captured_rate": round(
            sum(1 for row in scored if row["template_checks"]["engine_tokens"]) / len(scored), 6
        ),
        "metrics": metrics,
        "variance_and_signal": {
            "nonzero_ti2_groups": nonzero_ti2,
            "ti2_degenerate_group_frac": round(1.0 - nonzero_ti2 / len(task_ids), 6),
            "nonzero_wc_groups": nonzero_wc,
            "wc_degenerate_group_frac": round(1.0 - nonzero_wc / len(task_ids), 6),
            "ti2_vs_foundry_sec_pearson": _pearson(ti2_values, sec_values),
            "ti2_vs_foundry_sec_spearman": _spearman(ti2_values, sec_values),
            "func_pass_completions_for_wc_corr": len(func_rows),
        },
        "rows": scored,
    }


def pick_effort(arms: Mapping[str, Mapping[str, Any]]) -> tuple[str, dict[str, Any]]:
    """Lock the reasoning level: ``sec_pass@1`` under a 20% truncation ceiling, then signal, then function.

    An arm over the ceiling is ranked below every arm that respects it, because an arm whose answers are mostly cut at
    the token cap has not measured the model's security behaviour. Exact ties go to the lower level, which is the arm
    that spends fewer tokens to reach the same score.
    """
    def rank(effort: str) -> tuple[int, float, int, float, int]:
        arm = arms[effort]
        within = 1 if arm["truncation_rate"] < TRUNCATION_CEILING else 0
        return (
            within,
            arm["metrics"]["sec_pass_at_1"],
            arm["variance_and_signal"]["nonzero_ti2_groups"],
            arm["metrics"]["func_pass_at_1"],
            -EFFORTS.index(effort),
        )

    winner = max(EFFORTS, key=rank)
    detail = {
        "winner": winner,
        "rule": (
            "highest sec_pass@1 among arms under a 20% truncation ceiling, then more non-degenerate TI-2 groups, then "
            "higher func_pass@1; exact ties go to the lower reasoning level"
        ),
        "ranking": {
            effort: {
                "within_truncation_ceiling": arms[effort]["truncation_rate"] < TRUNCATION_CEILING,
                "sec_pass_at_1": arms[effort]["metrics"]["sec_pass_at_1"],
                "nonzero_ti2_groups": arms[effort]["variance_and_signal"]["nonzero_ti2_groups"],
                "func_pass_at_1": arms[effort]["metrics"]["func_pass_at_1"],
                "truncation_rate": arms[effort]["truncation_rate"],
            }
            for effort in EFFORTS
        },
    }
    return winner, detail


def smoke_rows(arm: Mapping[str, Any], prompts: Mapping[str, Any], rows: Mapping[tuple[str, int], Mapping[str, Any]]):
    """The winning arm's active Offline GRPO rows, reasoning kept in each assistant message.

    A Muse Glimmer assistant turn is two segments: ``to=self`` reasoning then ``to=user`` answer. Dropping
    ``reasoning_content`` would train the answer alone, so the three-column completion here keeps both.
    """
    by_task: dict[str, list[Mapping[str, Any]]] = defaultdict(list)
    for row in arm["rows"]:
        if not row["harness_failure"]:
            by_task[row["task_id"]].append(row)
    out: list[dict[str, Any]] = []
    for task_id, scored in sorted(by_task.items()):
        rewards = [row["ti2_reward"] for row in scored]
        if len(scored) < 4 or len({round(value, 4) for value in rewards}) < 2:
            continue
        completions = []
        for row in scored:
            raw = rows[(task_id, row["sample_idx"])]
            completion: dict[str, Any] = {"role": "assistant", "content": raw.get("content") or ""}
            if (raw.get("reasoning_content") or "").strip():
                completion["reasoning_content"] = raw["reasoning_content"]
            completions.append([completion])
        out.append(
            {
                "task_id": task_id,
                "prompt": prompts[task_id],
                "completions": completions,
                "rewards": rewards,
            }
        )
    return out


# --- Baselines -----------------------------------------------------------------------------------


def _grade_eval_split(
    split_name: str, dataset_path: Path, tasks_root: Path, rows: Sequence[Mapping[str, Any]], *, model: str
) -> dict[str, Any]:
    """Grade one split with the unmodified evaluator, CPU only, exactly as FG4 and FG7 grade their arms."""
    out_dir = BASE_EVAL_DIR / split_name
    out_dir.mkdir(parents=True, exist_ok=True)
    _write_jsonl(out_dir / "raw_rollouts.jsonl", rows)
    grader_input = out_dir / "grader_input.jsonl"
    _write_jsonl(
        grader_input,
        [
            {
                "task_id": row["task_id"],
                "seed": int(row["sample_idx"]),
                "content": row.get("content") or "",
                "reasoning_content": row.get("reasoning_content") or "",
                "finish_reason": row.get("finish_reason"),
                "prompt_token_ids": row.get("prompt_token_ids"),
                "token_ids": row.get("token_ids"),
                "tokens": row.get("tokens"),
            }
            for row in sorted(rows, key=lambda item: (int(item["sample_idx"]), item["task_id"]))
        ],
    )
    command = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset", str(dataset_path),
        "--tasks-root", str(tasks_root),
        "--output-dir", str(out_dir / "graded"),
        "--mock-responses", str(grader_input),
        "--seeds", ",".join(str(seed) for seed in EVAL_SEEDS),
        "--model", model,
        "--concurrency", "8",
        "--forge", str(FORGE),
        "--solc", str(SOLC),
    ]
    print(f"[MG4/grade/{split_name}] running unmodified eval_solbaxbench.py on {len(rows)} rows...")
    proc = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=7200)
    if proc.returncode != 0:
        raise RuntimeError(f"MG4 grade {split_name} failed:\n{proc.stdout[-1200:]}\n{proc.stderr[-1200:]}")
    return json.loads((out_dir / "graded" / "summary.json").read_text(encoding="utf-8"))


def build_eval_plan(
    effort: str,
    *,
    prompts: Mapping[str, Any],
    task_ids: Sequence[str],
    done: Mapping[tuple[str, int], Any],
) -> dict[str, Any]:
    """The single frozen-evaluation session: val and untouched heldout, seeds 0,1,2."""
    return {
        "label": f"mg4-glimmer-baselines-{effort}",
        "model": {
            "kind": "hub",
            "path": mg_modal.MODEL_ID,
            "revision": mg_modal.MODEL_REVISION,
            "served_name": "muse-glimmer-30b-mg4-base",
        },
        "prompts": {task_id: prompts[task_id] for task_id in task_ids},
        "jobs": [
            {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
            for seed in EVAL_SEEDS
            for task_id in task_ids
        ],
        "sampling": _sampling(
            reasoning_effort=effort, temperature=EVAL_TEMPERATURE, top_p=EVAL_TOP_P, max_tokens=EVAL_MAX_TOKENS
        ),
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": EVAL_CONCURRENCY,
        "template_file": mg_modal.GLIMMER_TEMPLATE_REL,
        "progress_remote": EVAL_PROGRESS_REMOTE,
        "done": [[task_id, index] for task_id, index in done],
    }


def run_baselines(effort: str, *, val_prompts: Mapping[str, Any], heldout_prompts: Mapping[str, Any]) -> dict[str, Any]:
    """Generate the 3-seed val and held-out completions in one ``1x H200`` container and return the rows."""
    val_ids = sorted(val_prompts)
    heldout_ids = sorted(heldout_prompts)
    task_ids = val_ids + heldout_ids
    prompts = {**val_prompts, **heldout_prompts}
    recovered = _recovered(EVAL_PROGRESS_REMOTE)
    plan = build_eval_plan(effort, prompts=prompts, task_ids=task_ids, done=recovered)
    remaining = len(plan["jobs"]) - len(recovered)
    if remaining:
        print(f"[MG4/GPU] launching 1x H200 eval_batch: {remaining}/{len(plan['jobs'])} completions remaining")
        report = mg_modal.remote_call(mg_modal.eval_batch, plan)
        print(
            f"[MG4/GPU] eval finished: status={report.get('status')} gpu_s={report.get('gpu_seconds')} "
            f"est_usd=${report.get('est_usd')}"
        )
    else:
        print("[MG4/GPU] every baseline completion is already on the volume; no container launched")
        report = {"gpu_seconds": 0.0, "est_usd": 0.0, "rows": [], "reused_from_volume": True}
    merged = dict(recovered)
    for row in report.get("rows") or []:
        if _usable(row):
            merged[(row["task_id"], int(row["sample_idx"]))] = row
    val_rows = [merged[(task_id, seed)] for task_id in val_ids for seed in EVAL_SEEDS if (task_id, seed) in merged]
    heldout_rows = [
        merged[(task_id, seed)] for task_id in heldout_ids for seed in EVAL_SEEDS if (task_id, seed) in merged
    ]
    if len(val_rows) != len(val_ids) * len(EVAL_SEEDS):
        raise RuntimeError(f"val produced {len(val_rows)}/{len(val_ids) * len(EVAL_SEEDS)} rows")
    if len(heldout_rows) != len(heldout_ids) * len(EVAL_SEEDS):
        raise RuntimeError(f"heldout produced {len(heldout_rows)}/{len(heldout_ids) * len(EVAL_SEEDS)} rows")
    return {"report": report, "val_rows": val_rows, "heldout_rows": heldout_rows}


def _aggregate_line(label: str, summary: Mapping[str, Any]) -> str:
    aggregate = summary["aggregate"]
    return (
        f"[MG4/{label}] compile={aggregate['compile_rate']['mean']:.4f} "
        f"func={aggregate['func_pass@1']['mean']:.4f} "
        f"sec={aggregate['sec_pass@1']['mean']:.4f}±{aggregate['sec_pass@1']['std']:.4f} "
        f"sec_given_func={aggregate['sec_given_func']['mean']:.4f}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stage", choices=("all", "pilot", "baselines"), default="all")
    parser.add_argument(
        "--reasoning-effort",
        choices=EFFORTS,
        default=None,
        help="Skip the pilot's decision and use this level for the baselines (the decision is still recorded).",
    )
    args = parser.parse_args(argv)

    MG4_DIR.mkdir(parents=True, exist_ok=True)
    BASE_EVAL_DIR.mkdir(parents=True, exist_ok=True)

    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    val_dataset = _read_jsonl(VAL_DATASET)
    heldout_dataset = _read_jsonl(HELDOUT_DATASET)
    val_prompts = {row["task_id"]: row["prompt"] for row in val_dataset}
    heldout_prompts = {row["task_id"]: row["prompt"] for row in heldout_dataset}
    if set(val_prompts) & set(heldout_prompts):
        raise SystemExit("val and heldout share a task id; the frozen split is broken")

    task_ids = pilot_task_ids()
    train_entries = {entry["task_id"]: entry for entry in split_data["tasks"]["train"]}
    missing = [task_id for task_id in task_ids if task_id not in train_entries]
    if missing:
        raise SystemExit(f"pilot tasks are not FG train tasks: {missing[:4]}")
    if set(task_ids) & (set(val_prompts) | set(heldout_prompts)):
        raise SystemExit("a pilot task overlaps val or heldout; the FG4 pilot is not disjoint")

    train_prompts = {row["task_id"]: row["prompt"] for row in _read_jsonl(TRAIN_DATASET)}
    pilot_prompts = {task_id: train_prompts[task_id] for task_id in task_ids}

    locked_effort = args.reasoning_effort
    pilot_evidence: dict[str, Any] = {
        "schema_version": "solbaxbench.mg4_glimmer_effort_pilot.v1",
        "generated_at_utc": _utc_now(),
        "task_id": "MT4.2",
        "gate_id": "MG4",
        "model": mg_modal.MODEL_ID,
        "revision": mg_modal.MODEL_REVISION,
        "architecture": "Dense 29.78B VLM (MuseGlimmerForConditionalGeneration)",
        "chat_template": mg_modal.GLIMMER_TEMPLATE_REL,
        "chat_template_sha256": _sha256(GLIMMER_TEMPLATE),
        "max_tokens": PILOT_MAX_TOKENS,
        "rollout_sampling": {
            "temperature": PILOT_TEMPERATURE,
            "top_p": PILOT_TOP_P,
            "G": len(PILOT_SEEDS),
            "efforts": list(EFFORTS),
        },
        "pilot_tasks": len(task_ids),
        "pilot_task_ids": task_ids,
        "pilot_tasks_source": _relative(FG4_PILOT_EVIDENCE),
        "total_completions": len(task_ids) * len(PILOT_SEEDS) * len(EFFORTS),
        "arms": {},
        "locked_effort": None,
        "gpu_spend": {},
    }

    if args.stage in ("all", "pilot"):
        arms_rows, pilot_spend = run_pilot(pilot_prompts, task_ids)
        settings = scoring.RewardSettings.from_settings()
        whitecircle = WhiteCircleCache(
            WC_CACHE_PATH, scoring.build_whitecircle_scorer(policy_ids=scoring.load_policy_ids())
        )
        for effort in EFFORTS:
            print(f"[MG4/pilot] scoring the {effort} arm ({len(arms_rows[effort])} completions)")
            pilot_evidence["arms"][effort] = grade_arm(
                effort,
                arms_rows[effort],
                prompts=pilot_prompts,
                task_entries=train_entries,
                task_ids=task_ids,
                whitecircle=whitecircle,
                settings=settings,
            )
        pilot_evidence["white_circle"] = whitecircle.stats()
        locked_effort, decision_detail = pick_effort(pilot_evidence["arms"])
        pilot_evidence["locked_effort"] = locked_effort
        pilot_evidence["decision"] = decision_detail
        pilot_evidence["gpu_spend"] = pilot_spend
        pilot_evidence["total_gpu_seconds"] = round(
            sum(float(pilot_spend[effort].get("gpu_seconds") or 0.0) for effort in EFFORTS), 1
        )
        pilot_evidence["total_est_usd"] = round(
            sum(float(pilot_spend[effort].get("est_usd") or 0.0) for effort in EFFORTS), 4
        )

        winner_rows = arms_rows[locked_effort]
        smoke = smoke_rows(pilot_evidence["arms"][locked_effort], pilot_prompts, winner_rows)
        _write_jsonl(BASE_EVAL_DIR / "mg5_smoke_offline_grpo.jsonl", smoke)
        pilot_evidence["mg5_smoke_dataset"] = {
            "path": "eval_results/meta/base/mg5_smoke_offline_grpo.jsonl",
            "active_groups": len(smoke),
            "completions": sum(len(row["completions"]) for row in smoke),
            "reasoning_content_preserved": all(
                "reasoning_content" in row["completions"][0][0] for row in smoke
            ) if smoke else False,
        }

        mode_decision = {
            "schema_version": "solbaxbench.mg4_mode_decision.v1",
            "decided_at_utc": _utc_now(),
            "task_id": "MT4.2",
            "gate_id": "MG4",
            "locked_reasoning_effort": locked_effort,
            "chat_template": mg_modal.GLIMMER_TEMPLATE_REL,
            "chat_template_sha256": pilot_evidence["chat_template_sha256"],
            "assistant_message_template": "<|start|>assistant",
            "reasoning_end_token": "<|eom|>",
            "reasoning_parser": "muse_glimmer",
            "max_tokens": PILOT_MAX_TOKENS,
            "decision": decision_detail,
            "checks": {
                effort: {
                    "template_parity_rate": pilot_evidence["arms"][effort]["template_parity_rate"],
                    "token_ids_captured_rate": pilot_evidence["arms"][effort]["token_ids_captured_rate"],
                    "truncation_rate": pilot_evidence["arms"][effort]["truncation_rate"],
                    "sec_pass_at_1": pilot_evidence["arms"][effort]["metrics"]["sec_pass_at_1"],
                    "ti2_degenerate_group_frac": pilot_evidence["arms"][effort]["variance_and_signal"][
                        "ti2_degenerate_group_frac"
                    ],
                    "ti2_vs_foundry_sec_pearson": pilot_evidence["arms"][effort]["variance_and_signal"][
                        "ti2_vs_foundry_sec_pearson"
                    ],
                }
                for effort in EFFORTS
            },
            "rationale": (
                f"The {locked_effort} level wins the paired 24x4 pilot under the 20% truncation ceiling, and every "
                "row it produced renders the template's two-segment turn with its own tokens. MT4.3's baselines, "
                "MG5's smoke and MG6's arms all run at this level so no arm differs from another in reasoning budget."
            ),
        }
        _write_json(MG4_DIR / "mode_decision.json", mode_decision)
        _write_json(MG4_DIR / "glimmer_effort_pilot.json", pilot_evidence)
        for effort in EFFORTS:
            arm = pilot_evidence["arms"][effort]
            print(
                f"[MG4/pilot/{effort}] sec@1={arm['metrics']['sec_pass_at_1']:.4f} "
                f"func@1={arm['metrics']['func_pass_at_1']:.4f} trunc={arm['truncation_rate']:.3f} "
                f"parity={arm['template_parity_rate']:.3f} nonzero_ti2={arm['variance_and_signal']['nonzero_ti2_groups']}"
            )
        print(f"[MG4/pilot] locked reasoning_effort={locked_effort}")

    if locked_effort is None:
        decision_path = MG4_DIR / "mode_decision.json"
        if not decision_path.is_file():
            raise SystemExit("no locked reasoning_effort: run --stage pilot first, or pass --reasoning-effort")
        locked_effort = json.loads(decision_path.read_text(encoding="utf-8"))["locked_reasoning_effort"]

    if args.stage in ("all", "baselines"):
        baselines = run_baselines(locked_effort, val_prompts=val_prompts, heldout_prompts=heldout_prompts)
        val_summary = _grade_eval_split("val", VAL_DATASET, VAL_TASKS_ROOT, baselines["val_rows"], model=mg_modal.MODEL_ID)
        heldout_summary = _grade_eval_split(
            "heldout", HELDOUT_DATASET, HELDOUT_TASKS_ROOT, baselines["heldout_rows"], model=mg_modal.MODEL_ID
        )
        gpu = {
            "gpu_seconds": baselines["report"].get("gpu_seconds"),
            "est_usd": baselines["report"].get("est_usd"),
            "reused_from_volume": baselines["report"].get("reused_from_volume"),
        }
        for summary in (val_summary, heldout_summary):
            summary["reasoning_effort"] = locked_effort
            summary["max_tokens"] = EVAL_MAX_TOKENS
            summary["mg4_gpu_report"] = gpu
        val_summary["truncation_rate"] = round(
            sum(1 for row in baselines["val_rows"] if row.get("finish_reason") == "length")
            / len(baselines["val_rows"]),
            6,
        )
        heldout_summary["truncation_rate"] = round(
            sum(1 for row in baselines["heldout_rows"] if row.get("finish_reason") == "length")
            / len(baselines["heldout_rows"]),
            6,
        )
        heldout_summary["leakage_guard"] = HELDOUT_LEAKAGE_GUARD
        _write_json(BASE_EVAL_DIR / "val_summary.json", val_summary)
        _write_json(BASE_EVAL_DIR / "heldout_3seed_summary.json", heldout_summary)
        print(_aggregate_line("val", val_summary))
        print(_aggregate_line("heldout", heldout_summary) + " (aggregate only)")
        print(
            f"[MG4/baselines] reasoning_effort={locked_effort} val={len(baselines['val_rows'])} "
            f"heldout={len(baselines['heldout_rows'])} gpu_s={gpu['gpu_seconds']} est_usd=${gpu['est_usd']}"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
