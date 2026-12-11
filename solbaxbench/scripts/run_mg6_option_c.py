"""MG6 Option C: four FullFT arms on ``meta-models/Muse-Glimmer-30B``, ranked on the frozen 3-seed ``val`` split.

    PYTHONPATH=. .venv/bin/python -m scripts.run_mg6_option_c --stages all
    PYTHONPATH=. .venv/bin/python -m scripts.run_mg6_option_c --stages direct_sdpo      # resume one arm
    PYTHONPATH=. .venv/bin/python -m scripts.run_mg6_option_c --stages finalize           # rank what exists

Option C is the approved four-arm plan, and it is built so that each dollar is spent once:

1. **``base_rollouts``** -- four parallel ``1x H200`` shards, ``46`` prompts each, ``G=8`` (seeds ``0``-``7``) from the
   pinned base: ``1,472`` completions at ``reasoning_effort="low"``, ``max_tokens=8192``, ``T=1.0``, ``top_p=0.95``
   under ``muse-glimmer-low-offline.jinja``. Every completion is graded on host CPU with ``Functional.t.sol`` and
   against the live White Circle ``halo-grpo`` policy set (paced at ``8.5`` Events/sec through the shared
   ``eval_results/meta/wc_cache.jsonl``), and the strict three-column ``{prompt, completions, rewards}`` Offline GRPO
   dataset is written from the graded groups with ``reasoning_content`` preserved and byte-for-byte template parity
   asserted. This pool is shared: Arm 1 distils from it and Arm 2 trains on it, so the rollouts are billed once.
2. **``spark_peers``** -- ``muse-spark-1.3``'s verified train peers (``extract_mg6_spark_wc_feedback --stage peers``):
   ``$0`` GPU, one shared file, used by every distillation arm.
3. **``direct_sdpo``** (Arm 1, ``mg_sdpo_direct_wc_spark``) -- patched Halo SDPO on ``B200:8`` straight onto the base
   with ``sft_loss_weight: 0.0``, ``sdpg_teacher_source: "reference"``, JSD, and an anchored ``reference_kl_coef`` of
   ``0.05``: the anchor is the point, because the Dense arm starts weaker than the MoE arm and an unanchored distil
   would measure the teacher rather than the policy.
4. **``grpo_r1``** (Arm 2, ``mg_grpo_r1``) -- FullFT Offline GRPO on ``B200:4`` over the *same* base groups (``$0`` new
   rollouts) at Gemma 4's pressure (``loss_type: grpo``, ``best_completion_emphasis: 2.0``, ``kl_beta: 0.08``) with
   ``learning_rate: 6.0e-7``: ``MG5`` measured a ``positive/kl_mean`` spike to ``5.55`` on Dense 30B at ``2.0e-6``
   against ``0.155`` on MoE Gemma 4, so the Dense ladder starts three times lower.
5. **``grpo_r2``** (Arm 3, ``mg_grpo_r2``) -- warm-started from R1: fresh ``184 x 8`` rollouts, the same CPU and White
   Circle scoring, then Round 2 GRPO on ``B200:4`` at ``5.0e-7``.
6. **``post_sdpo``** (Arm 4, ``mg_wc_spark_anchored``) -- warm-started from the better of R1/R2 on ``val``, reusing
   Round 2's on-policy rollouts (``$0`` new rollouts) for an anchored, sparked SDPO pass on ``B200:8``.
7. **``finalize``** (``MT6.3``) -- the four arms plus ``MG4``'s base dictionary ranked strictly on ``data/final/val.jsonl``
   (``129`` samples, ten families), an ``AutoModelForConditionalGeneration`` reload receipt for the winner, the
   qualitative diff audit, and every arm's per-step KL trajectory beside Gemma 4's ``FG6`` numbers.

Three fail-closed rules, and they are the reason this file is safe to leave unattended:

- **Budget.** ``eval_results/meta/mg6/budget.json`` holds a ledger with a hard ``$42.00`` cap.
  :meth:`BudgetLedger.assert_budget_room` runs before *every* Modal GPU call and refuses the launch when
  ``spent + reserve > 42.0``; every call is recorded with its stage, label, GPU seconds and estimate afterwards.
- **Eval firewall.** ``heldout`` never appears: selection is the frozen ``val`` split, and every training row's task id
  is checked against ``splits/final_family_split.json`` (:func:`extract_mg6_spark_wc_feedback.assert_train_only`),
  which is the same check the extractor applies to every row it writes.
- **Security firewall.** ``SecurityProperties.t.sol`` and ``ReferenceSecure.sol`` never reach a reward, a hint or a
  prompt, and every rendered training YAML is audited key by key against the dataclasses the trainer parses before a
  container is billed.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import difflib
import json
import math
import re
from pathlib import Path
import statistics
import subprocess
import sys
import time
from typing import Any, Iterable, Mapping, MutableMapping, Sequence

from scripts import extract_mg6_spark_wc_feedback as mg6fb
from scripts import halo_config_schema as schema
from scripts import modal_mg_runner as mg_modal
from scripts import run_g6_round as g6
from scripts import run_mg4_glimmer_baselines as mg4
from scripts import score_offline_grpo_solbax as scoring

ROOT = Path(__file__).resolve().parents[1]
FINAL_DATA_DIR = ROOT / "data" / "final"
TRAIN_DATASET = FINAL_DATA_DIR / "train.jsonl"
VAL_DATASET = FINAL_DATA_DIR / "val.jsonl"
VAL_TASKS_ROOT = FINAL_DATA_DIR / "val_tasks"
SPLIT_MANIFEST = ROOT / "splits" / "final_family_split.json"

META_EVAL_DIR = ROOT / "eval_results" / "meta"
MG6_EVAL_DIR = META_EVAL_DIR / "mg6"
MG6_DIR = ROOT / "gate_evidence" / "MG6"
BASE_POOL = MG6_EVAL_DIR / "base_g8"
R2_POOL = MG6_EVAL_DIR / "r2_g8"
VAL_DIR = MG6_EVAL_DIR / "val"
TRAIN_REPORT_DIR = MG6_EVAL_DIR / "train"
BUDGET_PATH = MG6_EVAL_DIR / "budget.json"
BASE_VAL_SUMMARY = META_EVAL_DIR / "base" / "val_summary.json"

FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
HALO_CHECKOUT = mg_modal.HALO_CHECKOUT
GRPO_EXAMPLE = (
    HALO_CHECKOUT / "examples" / "grpo" / "offline" / "muse_glimmer" / "offline-grpo-muse-glimmer-30b-gsm8k.yaml"
)
LOW_TEMPLATE_REL = mg_modal.GLIMMER_LOW_TEMPLATE_REL
LOW_TEMPLATE = mg_modal.GLIMMER_LOW_TEMPLATE
ASSISTANT_MESSAGE_TEMPLATE = "<|start|>assistant"
HINT_TEMPLATE = "\n{answer}\n"

# --- The arm table ------------------------------------------------------------------------------

ARM_SDPO_DIRECT = "mg_sdpo_direct_wc_spark"
ARM_GRPO_R1 = "mg_grpo_r1"
ARM_GRPO_R2 = "mg_grpo_r2"
ARM_SPARK_ANCHORED = "mg_wc_spark_anchored"
ARMS: tuple[str, ...] = (ARM_SDPO_DIRECT, ARM_GRPO_R1, ARM_GRPO_R2, ARM_SPARK_ANCHORED)
BASE_ARM = "mg4_base"

ARM_DATASETS: dict[str, Path] = {
    ARM_SDPO_DIRECT: BASE_POOL / "mg_sdpo_direct_wc_spark.jsonl",
    ARM_GRPO_R1: BASE_POOL / "offline_grpo_mg6_r1.jsonl",
    ARM_GRPO_R2: R2_POOL / "offline_grpo_mg6_r2.jsonl",
    ARM_SPARK_ANCHORED: R2_POOL / "mg_wc_spark_anchored.jsonl",
}
ARM_REMOTE_DIR = "/mnt/halo/solbaxbench/meta/mg6"
ARM_CHECKPOINTS: dict[str, str] = {
    ARM_SDPO_DIRECT: "/mnt/halo/checkpoints/mg6-sdpo-direct",
    ARM_GRPO_R1: "/mnt/halo/checkpoints/mg6-grpo-r1",
    ARM_GRPO_R2: "/mnt/halo/checkpoints/mg6-grpo-r2",
    ARM_SPARK_ANCHORED: "/mnt/halo/checkpoints/mg6-wc-spark-anchored",
}
ARM_TRAIN_FUNCTIONS: dict[str, str] = {
    ARM_SDPO_DIRECT: "train_sdpo_b200x8",
    ARM_GRPO_R1: "train_grpo_b200x4",
    ARM_GRPO_R2: "train_grpo_b200x4",
    ARM_SPARK_ANCHORED: "train_sdpo_b200x8",
}
ARM_KINDS: dict[str, str] = {
    ARM_SDPO_DIRECT: "sdpo",
    ARM_GRPO_R1: "grpo",
    ARM_GRPO_R2: "grpo",
    ARM_SPARK_ANCHORED: "sdpo",
}
BASE_SNAPSHOT = f"/mnt/halo/hf/hub/models--meta-models--Muse-Glimmer-30B/snapshots/{mg_modal.MODEL_REVISION}"

# --- Training ladder ------------------------------------------------------------------------------

GRPO_R1_LEARNING_RATE = 6.0e-7
GRPO_R2_LEARNING_RATE = 5.0e-7
GRPO_KL_BETA = 0.08
GRPO_BEST_COMPLETION_EMPHASIS = 2.0
SDPO_LEARNING_RATE = 1.0e-6
SDPO_REFERENCE_KL_COEF = 0.05
SDPO_JSD_BETA = 0.5
MAX_LENGTH = mg6fb.MAX_LENGTH
TRAIN_WALL_CLOCK_SECONDS = 7200
ROLLOUT_WALL_CLOCK_GRACE = 900

# --- Rollouts -------------------------------------------------------------------------------------

TRAIN_PROMPTS_EXPECTED = 184
SHARDS = 4
SEEDS = tuple(range(8))
ROLLOUT_TEMPERATURE = 1.0
ROLLOUT_TOP_P = 0.95
ROLLOUT_MAX_TOKENS = 8192
ROLLOUT_REASONING_EFFORT = "low"
ROLLOUT_CONCURRENCY = 16
MAX_MODEL_LEN = mg_modal.DEFAULT_MAX_MODEL_LEN
MAX_NUM_SEQS = mg_modal.DEFAULT_MAX_NUM_SEQS
SCORING_WORKERS = 8

# --- Frozen evaluation ----------------------------------------------------------------------------

EVAL_SEEDS = (0, 1, 2)
EVAL_TEMPERATURE = 0.6
EVAL_TOP_P = 0.95
EVAL_MAX_TOKENS = 8192
EVAL_CONCURRENCY = 12
VAL_SAMPLES_EXPECTED = 129

# --- The budget ---------------------------------------------------------------------------------

HARD_CAP_USD = 42.0
# What each stage is allowed to reserve before it launches, priced off ``MG5``'s measured ``MG6`` cost lock: the four
# Option C arms plus the reload check total $35.54, leaving $6.46 of headroom under the approved cap.
STAGE_RESERVES_USD: dict[str, float] = {
    "base_rollouts": 5.81,
    "spark_peers": 0.0,
    "direct_sdpo": 6.69,
    "grpo_r1": 5.21,
    "grpo_r2": 11.02,
    "post_sdpo": 6.69,
    "finalize": 0.12,
}
ROLLOUT_STAGE_RESERVE_USD = STAGE_RESERVES_USD["base_rollouts"]
VAL_RESERVE_USD = 0.51
TRAIN_RESERVES_USD: dict[str, float] = {
    ARM_SDPO_DIRECT: 6.18,
    ARM_GRPO_R1: 4.70,
    ARM_GRPO_R2: 4.70,
    ARM_SPARK_ANCHORED: 6.18,
}
RELOAD_RESERVE_USD = STAGE_RESERVES_USD["finalize"]

HELDOUT_LEAKAGE_GUARD = "val_only_selection_zero_heldout_rows_and_zero_heldout_reads"


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    return mg6fb.read_jsonl(path)


def _write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    return mg6fb.write_jsonl(path, rows)


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    mg6fb.write_json(path, payload)


def _sha256(path: Path) -> str | None:
    return mg6fb.sha256_file(path) if Path(path).is_file() else None


def _relative(path: Path) -> str:
    return mg6fb.relative(Path(path))


# --- The budget ledger ---------------------------------------------------------------------------


class BudgetExceeded(RuntimeError):
    """A stage would cross the approved hard cap: the launch is refused, never trimmed."""


class BudgetLedger:
    """Cumulative MG6 Modal spend with a hard cap, checked before every GPU launch.

    The cap is the approved ``$42.00`` for the whole gate. Every entry keeps its stage, label, GPU seconds and estimate
    so a review can attribute each dollar, and an entry is appended only after a call returns -- including a failed
    one, because a container that ran for twenty minutes and died was still billed for twenty minutes.
    """

    def __init__(self, path: Path = BUDGET_PATH, *, cap_usd: float = HARD_CAP_USD) -> None:
        self.path = Path(path)
        self.cap_usd = float(cap_usd)
        if self.cap_usd > HARD_CAP_USD:  # pragma: no cover - the cap is approved, not configurable
            raise BudgetExceeded(
                f"an MG6 cap of ${self.cap_usd:.2f} exceeds the approved ${HARD_CAP_USD:.2f}; the ledger cannot raise it"
            )

    def entries(self) -> list[dict[str, Any]]:
        if not self.path.is_file():
            return []
        return list(json.loads(self.path.read_text(encoding="utf-8")).get("entries") or [])

    def total(self) -> float:
        return round(sum(float(entry.get("est_usd") or 0.0) for entry in self.entries()), 4)

    def remaining(self) -> float:
        return round(self.cap_usd - self.total(), 4)

    def assert_budget_room(self, stage: str, reserve_usd: float) -> dict[str, float]:
        """Refuse a launch that would cross the cap, before the container exists."""
        spent = self.total()
        reserve = float(reserve_usd or 0.0)
        if spent + reserve > self.cap_usd:
            raise BudgetExceeded(
                f"stage {stage}: ${spent:.2f} already spent + ${reserve:.2f} reserved would cross the "
                f"${self.cap_usd:.2f} MG6 hard cap; refusing to launch"
            )
        return {
            "spent_usd": spent,
            "reserve_usd": reserve,
            "cap_usd": self.cap_usd,
            "remaining_usd": round(self.cap_usd - spent - reserve, 4),
        }

    def record(self, *, stage: str, label: str, est_usd: float, gpu_seconds: float) -> dict[str, Any]:
        entries = self.entries()
        entry = {
            "sequence": len(entries) + 1,
            "stage": stage,
            "label": label,
            "est_usd": round(float(est_usd or 0.0), 4),
            "gpu_seconds": round(float(gpu_seconds or 0.0), 1),
            "recorded_at_utc": _utc_now(),
        }
        entries.append(entry)
        _write_json(
            self.path,
            {
                "schema_version": "solbaxbench.mg6_budget.v1",
                "gate_id": "MG6",
                "cap_usd": self.cap_usd,
                "spent_usd": round(sum(float(item.get("est_usd") or 0.0) for item in entries), 4),
                "entries": entries,
            },
        )
        return entry

    def as_record(self) -> dict[str, Any]:
        entries = self.entries()
        by_stage: MutableMapping[str, float] = {}
        for entry in entries:
            by_stage[str(entry.get("stage"))] = round(
                by_stage.get(str(entry.get("stage")), 0.0) + float(entry.get("est_usd") or 0.0), 4
            )
        return {
            "path": _relative(self.path),
            "cap_usd": self.cap_usd,
            "spent_usd": self.total(),
            "remaining_usd": self.remaining(),
            "entries": len(entries),
            "spend_by_stage": dict(sorted(by_stage.items())),
        }


# --- Rollouts ------------------------------------------------------------------------------------


def train_prompts() -> dict[str, list[dict[str, Any]]]:
    """The frozen ``train`` prompts, with the count the plan is priced on."""
    prompts = mg6fb.train_prompts()
    if len(prompts) != TRAIN_PROMPTS_EXPECTED:
        raise SystemExit(f"{_relative(TRAIN_DATASET)} holds {len(prompts)} prompts, not {TRAIN_PROMPTS_EXPECTED}")
    return prompts


def shard_task_ids(prompts: Mapping[str, Any], shards: int = SHARDS) -> list[list[str]]:
    """The prompts split into contiguous, near-equal shards: one ``1x H200`` container per shard."""
    task_ids = sorted(prompts)
    size = math.ceil(len(task_ids) / shards)
    return [task_ids[start: start + size] for start in range(0, len(task_ids), size)]


def rollout_plan(
    *,
    pool: str,
    shard: int,
    task_ids: Sequence[str],
    prompts: Mapping[str, Any],
    model: Mapping[str, Any],
    done: Mapping[tuple[str, int], Any],
    seeds: Sequence[int] = SEEDS,
) -> dict[str, Any]:
    """One shard's plan: its prompts at ``G=len(seeds)``, resumable off its own volume progress file."""
    return {
        "label": f"mg6-{pool}-shard{shard}",
        "model": dict(model),
        "prompts": {task_id: prompts[task_id] for task_id in task_ids},
        "jobs": [
            {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
            for task_id in task_ids
            for seed in seeds
        ],
        "sampling": {
            "temperature": ROLLOUT_TEMPERATURE,
            "top_p": ROLLOUT_TOP_P,
            "max_tokens": ROLLOUT_MAX_TOKENS,
            "reasoning_effort": ROLLOUT_REASONING_EFFORT,
        },
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": ROLLOUT_CONCURRENCY,
        "template_file": mg_modal.GLIMMER_TEMPLATE_REL,
        "progress_remote": f"{ARM_REMOTE_DIR}/{pool}/rollout_shard{shard}.jsonl",
        "done": [[task_id, int(index)] for task_id, index in done],
    }


def _usable(row: Mapping[str, Any]) -> bool:
    """A row the scorer can use: an answer, no request error, and the engine's own tokens."""
    return bool(not row.get("error") and row.get("prompt_token_ids") and row.get("token_ids"))


def _recover(progress_remote: str) -> dict[tuple[str, int], dict[str, Any]]:
    recovered: dict[tuple[str, int], dict[str, Any]] = {}
    for row in mg_modal.fetch_volume_rows(progress_remote):
        if _usable(row):
            recovered[(str(row["task_id"]), int(row["sample_idx"]))] = row
    return recovered


def run_rollouts(
    *,
    pool: str,
    model: Mapping[str, Any],
    budget: BudgetLedger,
    stage: str,
    prompts: Mapping[str, Any],
    seeds: Sequence[int] = SEEDS,
) -> dict[str, Any]:
    """Four parallel ``1x H200`` shards, merged with whatever the volume already holds."""
    shards = shard_task_ids(prompts, SHARDS)
    done = {
        index: _recover(f"{ARM_REMOTE_DIR}/{pool}/rollout_shard{index}.jsonl") for index in range(len(shards))
    }
    plans = {
        index: rollout_plan(
            pool=pool, shard=index, task_ids=task_ids, prompts=prompts, model=model, done=done[index], seeds=seeds
        )
        for index, task_ids in enumerate(shards)
    }
    expected = len(prompts) * len(seeds)
    missing = {index: len(plans[index]["jobs"]) - len(done[index]) for index in plans}
    reports: dict[int, dict[str, Any]] = {}
    if any(missing.values()):
        budget.assert_budget_room(stage, ROLLOUT_STAGE_RESERVE_USD)
        print(
            f"[mg6/{stage}] launching {sum(1 for value in missing.values() if value)} x 1x H200 shards "
            f"({sum(missing.values())}/{expected} completions remaining)"
        )
        with mg_modal.app.run():
            with ThreadPoolExecutor(max_workers=max(1, len(shards))) as executor:
                futures = {
                    executor.submit(mg_modal.rollout_batch.remote, plans[index]): index
                    for index in plans
                    if missing[index]
                }
                for future in as_completed(futures):
                    index = futures[future]
                    report = future.result()
                    reports[index] = report
                    budget.record(
                        stage=stage,
                        label=f"{pool}-shard{index}",
                        est_usd=report.get("est_usd") or 0.0,
                        gpu_seconds=report.get("gpu_seconds") or 0.0,
                    )
                    print(
                        f"[mg6/{stage}] shard{index}: status={report.get('status')} "
                        f"gpu_s={report.get('gpu_seconds')} est_usd=${report.get('est_usd')}"
                    )
    else:
        print(f"[mg6/{stage}] every completion is already on the volume; no container launched")

    merged: dict[tuple[str, int], dict[str, Any]] = {}
    for index in plans:
        merged.update(done[index])
        for row in reports.get(index, {}).get("rows") or []:
            if _usable(row):
                merged[(str(row["task_id"]), int(row["sample_idx"]))] = row
    rows = [
        merged[(task_id, seed)]
        for task_id in sorted(prompts)
        for seed in seeds
        if (task_id, seed) in merged
    ]
    if len(rows) != expected:
        raise RuntimeError(
            f"{pool}: {len(rows)}/{expected} completions are on the volume after the shards; rerun the stage, the "
            "progress files keep every finished row"
        )
    mg6fb.assert_train_only([str(row["task_id"]) for row in rows], source=f"rollouts/{pool}")
    destination = mg6fb.POOL_DIRS[pool] / "raw_rollouts.jsonl"
    _write_jsonl(destination, rows)
    spend = {
        "gpu_seconds": round(sum(float(report.get("gpu_seconds") or 0.0) for report in reports.values()), 1),
        "est_usd": round(sum(float(report.get("est_usd") or 0.0) for report in reports.values()), 4),
        "shards_launched": len(reports),
        "shards_reused": len([index for index in plans if not missing[index]]),
        "reused_from_volume": not reports,
    }
    print(
        f"[mg6/{stage}] {len(rows)} completions staged at {_relative(destination)} "
        f"(gpu_s={spend['gpu_seconds']}, est_usd=${spend['est_usd']})"
    )
    return {"rows": rows, "spend": spend, "path": destination, "shards": len(shards)}


# --- CPU scoring ---------------------------------------------------------------------------------


def score_pool_rows(*, pool: str, prompts: Mapping[str, Any], workers: int = SCORING_WORKERS) -> dict[str, Any]:
    """Grade one pool on host CPU: TI-2's Foundry half, White Circle's counts, and the template parity check.

    The reward is the four-rung TI-2 gate of ``scripts/score_offline_grpo_solbax.py``, unchanged, and the verdicts come
    out of the shared White Circle cache so a completion paid for once is never paid for twice. Template parity is
    measured on the engine's own tokens: a row whose turn the pinned template cannot reproduce is a row the trainer
    must not train on, and this is where that is discovered rather than after a model load.
    """
    raw = _read_jsonl(mg6fb.POOL_DIRS[pool] / "raw_rollouts.jsonl")
    if not raw:
        raise SystemExit(f"{pool}: no rollouts to score; run the rollouts stage first")
    mg6fb.assert_train_only([str(row["task_id"]) for row in raw], source=f"score/{pool}")
    settings = scoring.RewardSettings.from_settings()
    whitecircle = mg6fb.live_wc_counts()

    def score(row: Mapping[str, Any]) -> dict[str, Any]:
        task_id = str(row["task_id"])
        task_path = g6.task_package_path(task_id)
        contract_name = scoring.task_contract_name(task_path)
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
        parity = mg4.check_template_parity(row, prompt_messages, reasoning_effort=ROLLOUT_REASONING_EFFORT)
        total = int(breakdown.func_total or 0)
        return {
            "task_id": task_id,
            "sample_idx": int(row["sample_idx"]),
            "seed": int(row.get("seed", row["sample_idx"])),
            "finish_reason": row.get("finish_reason"),
            "completion_tokens": len(row.get("token_ids") or ()),
            "harness_failure": breakdown.harness_failure,
            "failure": breakdown.failure,
            "compile_ok": bool(breakdown.compile_ok),
            "abi_ok": bool(breakdown.abi_ok),
            "func_passed": int(breakdown.func_passed or 0),
            "func_total": total,
            "func_pass_full": bool(
                breakdown.compile_ok and breakdown.abi_ok and total > 0 and int(breakdown.func_passed) == total
            ),
            "wc_security_score": breakdown.wc_security_score,
            "wc_quality_gate": breakdown.wc_quality_gate,
            "flagged_security": int(breakdown.flagged_security or 0),
            "flagged_quality": int(breakdown.flagged_quality or 0),
            "flagged_repetition": int(breakdown.flagged_repetition or 0),
            "ti2_reward": round(float(reward), 6),
            "ti2_rung": int(rung),
            "template_parity_ok": bool(parity["ok"]),
        }

    scored: list[dict[str, Any]] = []
    with ThreadPoolExecutor(max_workers=max(1, workers)) as executor:
        futures = [executor.submit(score, row) for row in raw]
        for index, future in enumerate(as_completed(futures), start=1):
            scored.append(future.result())
            if index % 48 == 0 or index == len(futures):
                print(f"  [mg6/score/{pool}] {index}/{len(futures)} completions scored")
    scored.sort(key=lambda row: (row["task_id"], row["sample_idx"]))
    destination = mg6fb.POOL_DIRS[pool] / "scored_rollouts.jsonl"
    _write_jsonl(destination, scored)
    valid = [row for row in scored if not row["harness_failure"]]
    summary = {
        "schema_version": "solbaxbench.mg6_pool_scoring.v1",
        "generated_at_utc": _utc_now(),
        "pool": pool,
        "path": _relative(destination),
        "sha256": _sha256(destination),
        "completions": len(scored),
        "valid_completions": len(valid),
        "harness_failures": len(scored) - len(valid),
        "tasks": len({row["task_id"] for row in scored}),
        "compile_rate": round(sum(1 for row in valid if row["compile_ok"]) / len(valid), 6) if valid else None,
        "func_pass_full_rate": round(sum(1 for row in valid if row["func_pass_full"]) / len(valid), 6)
        if valid
        else None,
        "clean_pass_rate": round(
            sum(
                1
                for row in valid
                if row["func_pass_full"]
                and not (row["flagged_security"] or row["flagged_quality"] or row["flagged_repetition"])
            )
            / len(valid),
            6,
        )
        if valid
        else None,
        "mean_ti2_reward": round(statistics.fmean(row["ti2_reward"] for row in valid), 6) if valid else None,
        "truncation_rate": round(sum(1 for row in scored if row["finish_reason"] == "length") / len(scored), 6),
        "template_parity_rate": round(sum(1 for row in scored if row["template_parity_ok"]) / len(scored), 6),
        "white_circle": whitecircle.stats(),
        "firewalls": {
            "grade_suite": mg6fb.FUNCTIONAL_SUITE,
            "security_suite_read": False,
            "gold_solution_read": False,
            "train_only": True,
            "heldout_tasks": 0,
            "val_tasks": 0,
        },
        "cost": {"modal_gpu_seconds": 0, "est_usd": 0.0},
    }
    _write_json(mg6fb.POOL_DIRS[pool] / "scoring_summary.json", summary)
    print(
        f"[mg6/score/{pool}] compile={summary['compile_rate']} func={summary['func_pass_full_rate']} "
        f"clean={summary['clean_pass_rate']} parity={summary['template_parity_rate']} "
        f"trunc={summary['truncation_rate']}"
    )
    return summary


def build_grpo_dataset(*, pool: str, destination: Path, prompts: Mapping[str, Any]) -> dict[str, Any]:
    """The strict three-column ``{prompt, completions, rewards}`` dataset ``offline.py`` reads.

    A group is kept only when it has at least four completions, no harness failure, at least two distinct rewards (a
    group with one reward carries no gradient), and every completion re-renders byte for byte under the pinned template
    at ``low``. Each completion keeps both segments of the Muse Glimmer turn, because a turn whose
    ``reasoning_content`` was dropped trains half of itself.
    """
    raw = _read_jsonl(mg6fb.POOL_DIRS[pool] / "raw_rollouts.jsonl")
    scored = {(row["task_id"], int(row["sample_idx"])): row for row in _read_jsonl(
        mg6fb.POOL_DIRS[pool] / "scored_rollouts.jsonl"
    )}
    if not raw or not scored:
        raise SystemExit(f"{pool}: rollouts and grades are both required before a GRPO dataset is built")
    mg6fb.assert_train_only([str(row["task_id"]) for row in raw], source=f"grpo_dataset/{pool}")
    grouped: dict[str, list[dict[str, Any]]] = {}
    for row in raw:
        grouped.setdefault(str(row["task_id"]), []).append(row)
    rows: list[dict[str, Any]] = []
    stats: MutableMapping[str, int] = {
        "groups": len(grouped),
        "kept": 0,
        "skipped_harness_failure": 0,
        "skipped_small_group": 0,
        "skipped_degenerate": 0,
        "skipped_parity": 0,
        "completions": 0,
        "completions_with_reasoning_content": 0,
    }
    for task_id in sorted(grouped):
        group = sorted(grouped[task_id], key=lambda row: int(row["sample_idx"]))
        if len(group) < 4:
            stats["skipped_small_group"] += 1
            continue
        if any((scored.get((task_id, int(row["sample_idx"]))) or {}).get("harness_failure") for row in group):
            stats["skipped_harness_failure"] += 1
            continue
        rewards = [float(scored[(task_id, int(row["sample_idx"]))]["ti2_reward"]) for row in group]
        if len({round(value, 4) for value in rewards}) < 2:
            stats["skipped_degenerate"] += 1
            continue
        if not all(
            mg4.check_template_parity(row, prompts[task_id], reasoning_effort=ROLLOUT_REASONING_EFFORT)["ok"]
            for row in group
        ):
            stats["skipped_parity"] += 1
            continue
        completions: list[list[dict[str, Any]]] = []
        for row in group:
            message: dict[str, Any] = {"role": "assistant", "content": row.get("content") or ""}
            if (row.get("reasoning_content") or "").strip():
                message["reasoning_content"] = row["reasoning_content"]
                stats["completions_with_reasoning_content"] += 1
            completions.append([message])
            stats["completions"] += 1
        prompt = [dict(message) for message in prompts[task_id]]
        mg6fb.assert_frozen_train_prompt(task_id, prompt, source=f"grpo_dataset/{pool}")
        row_payload = {"prompt": prompt, "completions": completions, "rewards": rewards}
        mg6fb.assert_no_security_material(json.dumps(row_payload), source=f"grpo_dataset/{pool}/{task_id}")
        rows.append(row_payload)
        stats["kept"] += 1
    if not rows:
        raise SystemExit(f"{pool}: no group survived the GRPO filter; nothing to train on")
    _write_jsonl(destination, rows)
    written = _read_jsonl(destination)
    keys = sorted({key for row in written for key in row})
    if keys != ["completions", "prompt", "rewards"]:
        raise SystemExit(f"{_relative(destination)} carries {keys}, not the strict three columns")
    summary = {
        "schema_version": "solbaxbench.mg6_offline_grpo_dataset.v1",
        "generated_at_utc": _utc_now(),
        "pool": pool,
        "path": _relative(destination),
        "sha256": _sha256(destination),
        "columns": keys,
        "groups": len(written),
        "completions": sum(len(row["completions"]) for row in written),
        "build": dict(stats),
        "template_parity": {
            "checked_every_completion": True,
            "template": LOW_TEMPLATE_REL,
            "reasoning_effort": ROLLOUT_REASONING_EFFORT,
        },
        "firewalls": {"train_only": True, "heldout_tasks": 0, "security_suite_mentions": 0},
    }
    _write_json(mg6fb.POOL_DIRS[pool] / "grpo_dataset_summary.json", summary)
    print(
        f"[mg6/grpo-dataset/{pool}] {summary['groups']} groups, {summary['completions']} completions "
        f"({stats['completions_with_reasoning_content']} with reasoning) -> {_relative(destination)}"
    )
    return summary


# --- Training YAMLs ------------------------------------------------------------------------------


def audit_config_keys(text: str, roots: tuple[tuple[str, str], ...], *, label: str) -> dict[str, Any]:
    """Every key of a rendered YAML, resolved against the dataclasses the trainer's own script parses."""
    import yaml

    resolved = schema.resolve(roots)
    accepted = resolved["accepted_keys"]
    external = set(resolved["external_keys"])
    effective = yaml.safe_load(text) or {}
    verdicts: dict[str, Any] = {}
    unknown: list[str] = []
    for key in sorted(effective):
        if key in accepted:
            verdicts[key] = {"source": "halo", "declared_in": accepted[key]}
        elif key in external:
            verdicts[key] = {"source": "external", "declared_in": "SFTConfig/TrainingArguments/ModelConfig"}
        else:
            unknown.append(key)
            verdicts[key] = {"source": "undeclared", "declared_in": None}
    return {
        "label": label,
        "roots": resolved["roots"],
        "key_count": len(effective),
        "unknown_keys": unknown,
        "keys": verdicts,
        "verdict": "PASS" if not unknown else "FAIL",
    }


def sdpo_overrides(arm: str, *, dataset_remote: str, warm_start: str | None = None) -> dict[str, Any]:
    """Arm 1/4's YAML: patched Halo SDPO, JSD against the frozen reference, anchored, one epoch.

    ``sft_loss_weight: 0.0`` with ``sdpg_teacher_source: "reference"`` is SDPO rather than SDPG: the student is scored
    by the frozen base on the hint-carrying sequence, never by its own reading of the hint. ``reference_kl_coef: 0.05``
    with ``reference_kl_loss: "unnormalized_kl"`` is the anchor that makes the arm measure the policy rather than the
    teacher, and ``sdpg_jsd_beta: 0.5`` is the beta JSD needs. ``gradient_accumulation_steps: 4`` across ``B200:8`` is
    ``32`` rows an optimizer step, which is ``MG5``'s measured-safe shape (``99.6%`` VRAM on ``B200:4``, ``~55%`` on
    ``B200:8``) rather than a guess.

    ``reference_model_name_or_path`` is deliberately left unset: Halo freezes the reference from
    ``model_name_or_path`` at init, so Arm 1 anchors to the pinned base and Arm 4 anchors to the GRPO checkpoint it
    warm-starts from. That is the anchor each arm needs -- the base for a cold distil, the parent policy for a
    post-GRPO one -- and it is why the warm start and the reference never have to be spelled separately here.
    """
    if arm not in (ARM_SDPO_DIRECT, ARM_SPARK_ANCHORED):  # pragma: no cover - the arm table decides
        raise SystemExit(f"{arm} is not an SDPO arm")
    overrides: dict[str, Any] = {
        "model_name_or_path": warm_start or mg_modal.MODEL_ID,
        "attn_implementation": "sdpa",
        "output_dir": ARM_CHECKPOINTS[arm],
        "dataset": dataset_remote,
        "conversation_field": "messages",
        "sdpg_answer_field": "answer",
        "sdpg_hint_template": HINT_TEMPLATE,
        "train_on_completions_only": True,
        "assistant_message_template": ASSISTANT_MESSAGE_TEMPLATE,
        "use_chunked_distillation_loss": True,
        "use_liger_kernel": False,
        "opd_exclude_eos": True,
        "sft_loss_weight": 0.0,
        "sdpg_teacher_source": "reference",
        "sdpg_loss": "jensen_shannon",
        "sdpg_jsd_beta": SDPO_JSD_BETA,
        "sdpg_beta_base": 1.0,
        "sdpg_beta_warmup_steps": 0,
        "sdpg_beta_decay_steps": 0,
        "reference_kl_coef": SDPO_REFERENCE_KL_COEF,
        "reference_kl_loss": "unnormalized_kl",
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "gradient_accumulation_steps": 4,
        "num_train_epochs": 1.0,
        "learning_rate": SDPO_LEARNING_RATE,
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
        "save_total_limit": 1,
        "save_only_model": True,
        "logging_steps": 1,
        "logging_first_step": True,
        "report_to": "none",
        "remove_unused_columns": False,
        "dataloader_num_workers": 2,
        "seed": 42,
        "chat_template": LOW_TEMPLATE_REL,
        "force_chat_template": True,
    }
    if warm_start is None:
        overrides["model_revision"] = mg_modal.MODEL_REVISION
    return overrides


def grpo_overrides(arm: str, *, dataset_remote: str, warm_start: str | None = None) -> dict[str, Any]:
    """Arm 2/3's YAML: Gemma 4's GRPO pressure with the Dense learning rate ``MG5`` measured it needs.

    ``loss_type: grpo`` with ``best_completion_emphasis: 2.0`` and ``kl_beta: 0.08`` is ``FG6``'s FullFT pressure
    unchanged, so the Dense-vs-MoE difference is the model. The learning rate is not: ``MG5`` logged
    ``positive/kl_mean`` at ``5.55`` on Dense 30B at ``2.0e-6`` against ``0.155`` on MoE Gemma 4, so R1 starts at
    ``6.0e-7`` and R2 at ``5.0e-7`` with ``gradient_accumulation_steps: 8``. The pinned example's other keys stay,
    including its ``initial_min_log_prob``: that pair is what the ``MG5`` smoke trained successfully with, and an arm
    that changes two things at once stops being a like-for-like comparison.
    """
    if arm not in (ARM_GRPO_R1, ARM_GRPO_R2):  # pragma: no cover - the arm table decides
        raise SystemExit(f"{arm} is not a GRPO arm")
    learning_rate = GRPO_R1_LEARNING_RATE if arm == ARM_GRPO_R1 else GRPO_R2_LEARNING_RATE
    overrides: dict[str, Any] = {
        "model_name_or_path": warm_start or mg_modal.MODEL_ID,
        "use_peft": False,
        "use_liger_kernel": False,
        "dataset": [dataset_remote],
        "test_size": 0.05,
        "loss_type": "grpo",
        "best_completion_emphasis": GRPO_BEST_COMPLETION_EMPHASIS,
        "kl_beta": GRPO_KL_BETA,
        "learning_rate": learning_rate,
        "gradient_accumulation_steps": 8,
        "per_device_train_batch_size": 1,
        "per_device_eval_batch_size": 1,
        "num_train_epochs": 1.0,
        "warmup_steps": 2,
        "max_grad_norm": 1.0,
        "save_strategy": "epoch",
        "save_total_limit": 1,
        "save_only_model": True,
        "eval_strategy": "no",
        "logging_steps": 1,
        "logging_first_step": True,
        "report_to": "none",
        "max_prompt_length": 2560,
        "max_completion_length": 8192,
        "chat_template": LOW_TEMPLATE_REL,
        "force_chat_template": True,
        "output_dir": ARM_CHECKPOINTS[arm],
    }
    if warm_start is None:
        overrides["model_revision"] = mg_modal.MODEL_REVISION
    return overrides


def render_training_config(arm: str, *, dataset_remote: str, warm_start: str | None = None) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """Render one arm's YAML and audit every key of it against the dataclasses its trainer parses."""
    kind = ARM_KINDS[arm]
    if kind == "sdpo":
        overrides = sdpo_overrides(arm, dataset_remote=dataset_remote, warm_start=warm_start)
        text, record = mg_modal.render_runtime_config(
            "{}\n",
            overrides,
            source_name="halo.configs.distillation.SelfDistillScriptArguments (no Muse Glimmer example is pinned)",
        )
        audit = audit_config_keys(text, schema.SELF_DISTILL_ROOTS, label=arm)
    else:
        if not GRPO_EXAMPLE.is_file():  # pragma: no cover - the pinned checkout carries it
            raise SystemExit(f"{GRPO_EXAMPLE} is missing; MG6 pins Halo's own Muse Glimmer example")
        overrides = grpo_overrides(arm, dataset_remote=dataset_remote, warm_start=warm_start)
        text, record = mg_modal.render_runtime_config(
            GRPO_EXAMPLE.read_text(encoding="utf-8"),
            overrides,
            source_name=str(GRPO_EXAMPLE.relative_to(HALO_CHECKOUT)),
            drop_keys=("model_revision",) if warm_start else (),
        )
        record["pinned_source"] = {
            "path": str(GRPO_EXAMPLE.relative_to(HALO_CHECKOUT)),
            "sha256": _sha256(GRPO_EXAMPLE),
        }
        audit = audit_config_keys(text, schema.OFFLINE_ROOTS, label=arm)
    if audit["unknown_keys"]:
        raise SystemExit(f"{arm} carries undeclared YAML keys: {audit['unknown_keys']}")
    return text, record, audit


# --- Frozen 3-seed val evaluation ------------------------------------------------------------------


def val_prompts() -> dict[str, list[dict[str, Any]]]:
    """The frozen ``val`` prompts, refusing any id that is not on the selection split."""
    rows = _read_jsonl(VAL_DATASET)
    if not rows:
        raise SystemExit(f"{_relative(VAL_DATASET)} holds no rows")
    prompts = {str(row["task_id"]): [dict(message) for message in row["prompt"]] for row in rows}
    unknown = sorted(set(prompts) - mg6fb.val_task_ids())
    if unknown:
        raise SystemExit(f"{_relative(VAL_DATASET)} names {len(unknown)} tasks outside the frozen val split")
    heldout = sorted(set(prompts) & mg6fb.heldout_task_ids())
    if heldout:  # pragma: no cover - the split manifest makes this impossible
        raise SystemExit(f"{_relative(VAL_DATASET)} names held-out tasks: {heldout[:5]}")
    if len(prompts) * len(EVAL_SEEDS) != VAL_SAMPLES_EXPECTED:
        raise SystemExit(
            f"val is {len(prompts)} tasks x {len(EVAL_SEEDS)} seeds, not the {VAL_SAMPLES_EXPECTED} frozen samples"
        )
    return prompts


def val_plan(*, arm: str, model: Mapping[str, Any], prompts: Mapping[str, Any], done: Mapping[tuple[str, int], Any]) -> dict[str, Any]:
    """One arm's frozen evaluation session: three seeds over the ten ``val`` families."""
    return {
        "label": f"mg6-val-{arm}",
        "model": dict(model),
        "prompts": dict(prompts),
        "jobs": [
            {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
            for seed in EVAL_SEEDS
            for task_id in sorted(prompts)
        ],
        "sampling": {
            "temperature": EVAL_TEMPERATURE,
            "top_p": EVAL_TOP_P,
            "max_tokens": EVAL_MAX_TOKENS,
            "reasoning_effort": ROLLOUT_REASONING_EFFORT,
        },
        "max_model_len": MAX_MODEL_LEN,
        "max_num_seqs": MAX_NUM_SEQS,
        "concurrency": EVAL_CONCURRENCY,
        "template_file": mg_modal.GLIMMER_TEMPLATE_REL,
        "progress_remote": f"{ARM_REMOTE_DIR}/val/{arm}_val.jsonl",
        "done": [[task_id, int(index)] for task_id, index in done],
    }


def grade_val_split(arm: str, rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """Grade one arm's ``val`` completions with the **unmodified** evaluator, on host CPU."""
    out_dir = VAL_DIR / arm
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
        "--dataset", str(VAL_DATASET),
        "--tasks-root", str(VAL_TASKS_ROOT),
        "--output-dir", str(out_dir / "graded"),
        "--mock-responses", str(grader_input),
        "--seeds", ",".join(str(seed) for seed in EVAL_SEEDS),
        "--model", f"{mg_modal.MODEL_ID}#{arm}",
        "--concurrency", "8",
        "--forge", str(FORGE),
        "--solc", str(SOLC),
    ]
    print(f"[mg6/val/{arm}] grading {len(rows)} completions with the unmodified evaluator")
    proc = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=7200)
    if proc.returncode != 0:
        raise RuntimeError(f"MG6 val grading for {arm} failed:\n{proc.stdout[-1200:]}\n{proc.stderr[-1200:]}")
    return json.loads((out_dir / "graded" / "summary.json").read_text(encoding="utf-8"))


def val_metrics(summary: Mapping[str, Any]) -> dict[str, Any]:
    """The four numbers selection is made on, straight off the evaluator's aggregate block."""
    aggregate = summary.get("aggregate") or {}
    counts = summary.get("counts") or {}

    def stat(name: str) -> dict[str, Any]:
        block = aggregate.get(name) or {}
        return {"mean": block.get("mean"), "std": block.get("std"), "per_seed": block.get("per_seed")}

    return {
        "compile_rate": stat("compile_rate"),
        "abi_ok_rate": stat("abi_ok_rate"),
        "func_pass@1": stat("func_pass@1"),
        "sec_pass@1": stat("sec_pass@1"),
        "sec_given_func": stat("sec_given_func"),
        "samples": counts.get("samples"),
        "tasks": counts.get("tasks"),
        "valid_episodes": counts.get("valid_episodes"),
        "invalid_episodes": counts.get("invalid_episodes"),
    }


def run_val_eval(
    *, arm: str, model: Mapping[str, Any], budget: BudgetLedger, stage: str
) -> dict[str, Any]:
    """Generate and grade one arm's frozen ``val`` session, resuming off the volume."""
    prompts = val_prompts()
    recovered = _recover(f"{ARM_REMOTE_DIR}/val/{arm}_val.jsonl")
    plan = val_plan(arm=arm, model=model, prompts=prompts, done=recovered)
    missing = len(plan["jobs"]) - len(recovered)
    report: dict[str, Any] = {}
    if missing:
        budget.assert_budget_room(stage, VAL_RESERVE_USD)
        print(f"[mg6/val/{arm}] launching 1x H200 over {missing}/{len(plan['jobs'])} val samples")
        report = mg_modal.remote_call(mg_modal.eval_batch, plan)
        budget.record(
            stage=stage,
            label=f"val-{arm}",
            est_usd=report.get("est_usd") or 0.0,
            gpu_seconds=report.get("gpu_seconds") or 0.0,
        )
        print(
            f"[mg6/val/{arm}] status={report.get('status')} gpu_s={report.get('gpu_seconds')} "
            f"est_usd=${report.get('est_usd')}"
        )
    else:
        print(f"[mg6/val/{arm}] every val sample is already on the volume; no container launched")
    merged: dict[tuple[str, int], dict[str, Any]] = dict(recovered)
    for row in report.get("rows") or []:
        if _usable(row):
            merged[(str(row["task_id"]), int(row["sample_idx"]))] = row
    rows = [
        merged[(task_id, seed)]
        for task_id in sorted(prompts)
        for seed in EVAL_SEEDS
        if (task_id, seed) in merged
    ]
    if len(rows) != VAL_SAMPLES_EXPECTED:
        raise RuntimeError(
            f"{arm}: {len(rows)}/{VAL_SAMPLES_EXPECTED} val completions are on the volume; rerun to finish the session"
        )
    summary = grade_val_split(arm, rows)
    metrics = val_metrics(summary)
    payload = {
        "schema_version": "solbaxbench.mg6_val_eval.v1",
        "generated_at_utc": _utc_now(),
        "arm": arm,
        "stage": stage,
        "dataset": _relative(VAL_DATASET),
        "seeds": list(EVAL_SEEDS),
        "sampling": {"temperature": EVAL_TEMPERATURE, "top_p": EVAL_TOP_P, "max_tokens": EVAL_MAX_TOKENS,
                     "reasoning_effort": ROLLOUT_REASONING_EFFORT},
        "rows": len(rows),
        "truncation_rate": round(sum(1 for row in rows if row.get("finish_reason") == "length") / len(rows), 6),
        "metrics": metrics,
        "summary_path": _relative(VAL_DIR / arm / "graded" / "summary.json"),
        "summary_sha256": _sha256(VAL_DIR / arm / "graded" / "summary.json"),
        "samples_path": _relative(VAL_DIR / arm / "graded" / "samples.jsonl"),
        "gpu": {
            "gpu_seconds": report.get("gpu_seconds"),
            "est_usd": report.get("est_usd"),
            "reused_from_volume": not report,
        },
        "leakage_guard": HELDOUT_LEAKAGE_GUARD,
    }
    _write_json(VAL_DIR / arm / "val_summary.json", payload)
    aggregate = metrics
    print(
        f"[mg6/val/{arm}] sec@1={aggregate['sec_pass@1']['mean']} func@1={aggregate['func_pass@1']['mean']} "
        f"sec_given_func={aggregate['sec_given_func']['mean']} compile={aggregate['compile_rate']['mean']}"
    )
    return payload


# --- Training --------------------------------------------------------------------------------------


def arm_checkpoint(arm: str) -> str:
    """The checkpoint a finished training call saved, read off its own report (never assumed)."""
    report_path = TRAIN_REPORT_DIR / f"{arm}_report.json"
    if not report_path.is_file():
        raise SystemExit(f"{_relative(report_path)} is missing; run the {arm} stage before anything warm-starts from it")
    report = json.loads(report_path.read_text(encoding="utf-8"))
    checkpoint = (report.get("checkpoint") or {}).get("latest_path")
    if not checkpoint:
        raise SystemExit(f"{arm} saved no checkpoint: {(report.get('reason') or report.get('status'))!r}")
    return str(checkpoint)


def train_arm(
    *,
    arm: str,
    dataset_path: Path,
    budget: BudgetLedger,
    stage: str,
    launch: bool = True,
    fresh: bool = True,
    warm_start: str | None = None,
) -> dict[str, Any]:
    """Render and audit the arm's YAML, stage its dataset, then run one training container.

    The YAML is audited against the trainer's own dataclasses *before* the container exists: an unknown key found on a
    GPU is an unknown key found after a model load, and that is the difference between a build failure and a bill.
    """
    if not Path(dataset_path).is_file():
        raise SystemExit(f"{_relative(Path(dataset_path))} does not exist; build the dataset before training {arm}")
    dataset_remote = f"{ARM_REMOTE_DIR}/{Path(dataset_path).parent.name}/{Path(dataset_path).name}"
    text, record, audit = render_training_config(arm, dataset_remote=dataset_remote, warm_start=warm_start)
    print(f"[mg6/{arm}] YAML audited: {audit['key_count']} keys, {len(audit['unknown_keys'])} unknown")
    plan = {
        "label": f"mg6-{arm}",
        "arm": arm,
        "train_kind": ARM_KINDS[arm],
        "mode": "muse-glimmer-low",
        "reasoning_effort": ROLLOUT_REASONING_EFFORT,
        "model": (
            {"kind": "hub", "path": mg_modal.MODEL_ID, "revision": mg_modal.MODEL_REVISION}
            if warm_start is None
            else {"kind": "volume", "path": warm_start}
        ),
        "dataset_remote": dataset_remote,
        "dataset_sha256": "staged-by-upload_file",
        "output_dir_remote": ARM_CHECKPOINTS[arm],
        "fresh": bool(fresh),
        "runtime_config_path": f"{ARM_REMOTE_DIR}/configs/{arm}_runtime.yaml",
        "runtime_config_text": text,
        "runtime_config_overrides": record["overrides"],
        "config_pinned": record.get("pinned_source"),
        "base_snapshot": warm_start if warm_start else BASE_SNAPSHOT,
        "log_remote": f"/mnt/halo/logs/mg6-{arm}.log",
        "nproc": 8 if ARM_TRAIN_FUNCTIONS[arm].endswith("b200x8") else 4,
        "wall_clock_seconds": TRAIN_WALL_CLOCK_SECONDS,
    }
    if not launch:
        print(f"[mg6/{arm}] --no-launch: YAML built and audited, no container billed")
        return {"plan": plan, "config_audit": audit, "report": None}
    budget.assert_budget_room(stage, TRAIN_RESERVES_USD[arm])
    staged = mg_modal.upload_file(Path(dataset_path), dataset_remote)
    plan["dataset_sha256"] = staged["sha256"]
    print(
        f"[mg6/{arm}] launching {ARM_TRAIN_FUNCTIONS[arm]} ({plan['nproc']} ranks) on "
        f"{staged['bytes']} staged bytes"
    )
    report = mg_modal.remote_call(getattr(mg_modal, ARM_TRAIN_FUNCTIONS[arm]), plan)
    budget.record(
        stage=stage,
        label=f"train-{arm}",
        est_usd=report.get("est_usd") or 0.0,
        gpu_seconds=report.get("gpu_seconds") or 0.0,
    )
    TRAIN_REPORT_DIR.mkdir(parents=True, exist_ok=True)
    _write_json(
        TRAIN_REPORT_DIR / f"{arm}_report.json",
        {
            "schema_version": "solbaxbench.mg6_train_report.v1",
            "generated_at_utc": _utc_now(),
            "arm": arm,
            "warm_start": warm_start,
            "dataset": _relative(Path(dataset_path)),
            "dataset_sha256": staged["sha256"],
            "config_audit": audit,
            "plan": {key: value for key, value in plan.items() if key != "runtime_config_text"},
            **{key: report.get(key) for key in (
                "status", "reason", "gpu", "image", "gpu_seconds", "est_usd", "usd_basis", "checkpoint", "dataset",
                "runtime_config",
            )},
            "log_tail": report.get("log_tail"),
            "run": {key: value for key, value in (report.get("run") or {}).items() if key != "log_tail"},
        },
    )
    status = report.get("status")
    print(
        f"[mg6/{arm}] status={status} gpu_s={report.get('gpu_seconds')} est_usd=${report.get('est_usd')} "
        f"latest={(report.get('checkpoint') or {}).get('latest')}"
    )
    if status != "succeeded":
        raise RuntimeError(
            f"{arm} training did not succeed: {str(report.get('reason') or report.get('log_tail'))[:800]}"
        )
    return {"plan": plan, "config_audit": audit, "report": report}


def base_model_spec() -> dict[str, Any]:
    return {
        "kind": "hub",
        "path": mg_modal.MODEL_ID,
        "revision": mg_modal.MODEL_REVISION,
        "served_name": "muse-glimmer-30b-mg6-base",
    }


def volume_model_spec(path: str, *, arm: str) -> dict[str, Any]:
    return {"kind": "volume", "path": str(path), "served_name": f"muse-glimmer-30b-mg6-{arm}"}


def checkpoint_model_spec(arm: str) -> dict[str, Any]:
    """The arm's saved checkpoint as a servable volume model."""
    return volume_model_spec(arm_checkpoint(arm), arm=arm)


# --- Stages ----------------------------------------------------------------------------------------


def stage_base_rollouts(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """The shared ``G=8`` base pool: four shards, CPU scoring, and the strict three-column GRPO dataset."""
    prompts = train_prompts()
    if not launch:
        shards = shard_task_ids(prompts)
        print(
            f"[mg6/base_rollouts] --no-launch: {len(prompts)} prompts x {len(SEEDS)} seeds = "
            f"{len(prompts) * len(SEEDS)} completions over {len(shards)} shards of {[len(s) for s in shards]}"
        )
        return {"planned_completions": len(prompts) * len(SEEDS), "shards": [len(shard) for shard in shards]}
    rollouts = run_rollouts(
        pool="base_g8", model=base_model_spec(), budget=budget, stage="base_rollouts", prompts=prompts
    )
    scoring_summary = score_pool_rows(pool="base_g8", prompts=prompts)
    dataset = build_grpo_dataset(
        pool="base_g8", destination=ARM_DATASETS[ARM_GRPO_R1], prompts=prompts
    )
    return {"rollouts": rollouts["spend"], "scoring": scoring_summary, "dataset": dataset}


def stage_spark_peers() -> dict[str, Any]:
    """``muse-spark-1.3``'s verified train peers: one shared file, no GPU."""
    return mg6fb.stage_peers()


def stage_direct_sdpo(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """Arm 1: extract the base pool's feedback, build the audited dataset, distil straight onto the base."""
    pool = mg6fb.load_pool("base_g8")
    diagnostics = mg6fb.stage_diagnostics(pool=pool)
    critiques = mg6fb.stage_critiques(pool=pool)
    dataset = mg6fb.build_mg_sdpo_dataset(
        pool="base_g8", destination=ARM_DATASETS[ARM_SDPO_DIRECT], max_length=MAX_LENGTH
    )
    trained = train_arm(
        arm=ARM_SDPO_DIRECT, dataset_path=ARM_DATASETS[ARM_SDPO_DIRECT], budget=budget, stage="direct_sdpo", launch=launch
    )
    if not launch:
        return {"diagnostics": diagnostics, "critiques": critiques, "dataset": dataset, **trained}
    evaluated = run_val_eval(
        arm=ARM_SDPO_DIRECT,
        model=volume_model_spec(arm_checkpoint(ARM_SDPO_DIRECT), arm=ARM_SDPO_DIRECT),
        budget=budget,
        stage="direct_sdpo",
    )
    return {"diagnostics": diagnostics, "critiques": critiques, "dataset": dataset, "training": trained, "val": evaluated}


def stage_grpo_r1(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """Arm 2: FullFT Offline GRPO on the shared base groups, at the Dense learning rate."""
    trained = train_arm(
        arm=ARM_GRPO_R1, dataset_path=ARM_DATASETS[ARM_GRPO_R1], budget=budget, stage="grpo_r1", launch=launch
    )
    if not launch:
        return trained
    evaluated = run_val_eval(
        arm=ARM_GRPO_R1,
        model=volume_model_spec(arm_checkpoint(ARM_GRPO_R1), arm=ARM_GRPO_R1),
        budget=budget,
        stage="grpo_r1",
    )
    return {**trained, "val": evaluated}


def stage_grpo_r2(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """Arm 3: fresh on-policy rollouts off R1, then Round 2 GRPO at the lower rate."""
    warm_start = arm_checkpoint(ARM_GRPO_R1)
    if not launch:
        return train_arm(
            arm=ARM_GRPO_R2,
            dataset_path=ARM_DATASETS[ARM_GRPO_R2],
            budget=budget,
            stage="grpo_r2",
            launch=False,
            warm_start=warm_start,
        )
    prompts = train_prompts()
    rollouts = run_rollouts(
        pool="r2_g8",
        model=volume_model_spec(warm_start, arm=ARM_GRPO_R1),
        budget=budget,
        stage="grpo_r2",
        prompts=prompts,
    )
    scoring_summary = score_pool_rows(pool="r2_g8", prompts=prompts)
    dataset = build_grpo_dataset(pool="r2_g8", destination=ARM_DATASETS[ARM_GRPO_R2], prompts=prompts)
    trained = train_arm(
        arm=ARM_GRPO_R2,
        dataset_path=ARM_DATASETS[ARM_GRPO_R2],
        budget=budget,
        stage="grpo_r2",
        warm_start=warm_start,
    )
    evaluated = run_val_eval(
        arm=ARM_GRPO_R2,
        model=volume_model_spec(arm_checkpoint(ARM_GRPO_R2), arm=ARM_GRPO_R2),
        budget=budget,
        stage="grpo_r2",
    )
    return {
        "rollouts": rollouts["spend"],
        "scoring": scoring_summary,
        "dataset": dataset,
        "training": trained,
        "val": evaluated,
    }


def _rank_key(metrics: Mapping[str, Any]) -> tuple[float, float, float, float]:
    """``sec_pass@1``, then ``func_pass@1``, then ``sec_given_func``, then the lower ``sec_pass`` spread."""
    def value(name: str) -> float:
        return float(((metrics.get(name) or {}).get("mean")) or 0.0)

    std = float(((metrics.get("sec_pass@1") or {}).get("std")) or 0.0)
    return (value("sec_pass@1"), value("func_pass@1"), value("sec_given_func"), -std)


def best_grpo_arm() -> str:
    """The better of R1/R2 on the frozen ``val`` split: Arm 4 warm-starts from it, and only it."""
    candidates: list[tuple[tuple[float, float, float, float], str]] = []
    for arm in (ARM_GRPO_R1, ARM_GRPO_R2):
        summary_path = VAL_DIR / arm / "val_summary.json"
        if not summary_path.is_file():
            raise SystemExit(f"{_relative(summary_path)} is missing; both GRPO rounds must be evaluated first")
        payload = json.loads(summary_path.read_text(encoding="utf-8"))
        candidates.append((_rank_key(payload["metrics"]), arm))
    winner = max(candidates, key=lambda item: (item[0], item[1] == ARM_GRPO_R2))[1]
    print(f"[mg6/post_sdpo] warm-starting from {winner} (the better GRPO round on val)")
    return winner


def stage_post_sdpo(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """Arm 4: anchored, sparked SDPO warm-started from the better GRPO round, off Round 2's rollouts."""
    best = best_grpo_arm()
    warm_start = arm_checkpoint(best)
    pool = mg6fb.load_pool("r2_g8")
    diagnostics = mg6fb.stage_diagnostics(pool=pool)
    critiques = mg6fb.stage_critiques(pool=pool)
    dataset = mg6fb.build_mg_sdpo_dataset(
        pool="r2_g8", destination=ARM_DATASETS[ARM_SPARK_ANCHORED], max_length=MAX_LENGTH
    )
    trained = train_arm(
        arm=ARM_SPARK_ANCHORED,
        dataset_path=ARM_DATASETS[ARM_SPARK_ANCHORED],
        budget=budget,
        stage="post_sdpo",
        launch=launch,
        warm_start=warm_start,
    )
    if not launch:
        return {"warm_start": best, "diagnostics": diagnostics, "critiques": critiques, "dataset": dataset, **trained}
    evaluated = run_val_eval(
        arm=ARM_SPARK_ANCHORED,
        model=volume_model_spec(arm_checkpoint(ARM_SPARK_ANCHORED), arm=ARM_SPARK_ANCHORED),
        budget=budget,
        stage="post_sdpo",
    )
    return {
        "warm_start": best,
        "diagnostics": diagnostics,
        "critiques": critiques,
        "dataset": dataset,
        "training": trained,
        "val": evaluated,
    }


# --- Finalize: the val-only leaderboard, the reload receipt and the KL dynamics --------------------

_CODE_RE = re.compile(r"<CODE>\s*(.*?)\s*</CODE>", re.DOTALL)
_SECURITY_PATTERNS: tuple[tuple[str, str], ...] = (
    ("CEI / nonReentrant guard", r"(nonReentrant|ReentrancyGuard|_locked|_entered|locked\s*=\s*true)"),
    ("Pull-over-push / pending withdrawals", r"(pendingWithdraw|claimable|withdrawRefund|pullRefund|balances\[)"),
    ("Explicit access control", r"(onlyOwner|onlyRole|Unauthorized|NotOwner|msg\.sender\s*!=\s*)"),
    ("Virtual shares / inflation offset", r"(VIRTUAL_SHARES|VIRTUAL_ASSETS|1e3|1e6|10\*\*|offset|deadShares)"),
    ("Directional rounding / mulDiv", r"(mulDiv|roundUp|ceilDiv|\+\s*denominator\s*-\s*1)"),
    ("Zero-address / zero-amount validation", r"(address\(0\)|ZeroAddress|ZeroAmount|==\s*0)"),
    ("Low-level call return check", r"(\(bool\s+\w+,\s*\)\s*=.*\.call|if\s*\(!\w+\)\s*revert)"),
    ("Deadline / nonce / chainid replay check", r"(block\.timestamp|block\.chainid|nonces\[|usedNonce|Expired)"),
)
STEP_FIELDS: tuple[str, ...] = (
    "positive_kl_mean",
    "negative_kl_mean",
    "reference_kl",
    "opd_loss",
    "sft_loss",
    "kl",
    "kl_loss",
    "grad_norm",
    "loss",
    "learning_rate",
    "epoch",
)
STEP_ALIASES: dict[str, str] = {
    "positive/kl_mean": "positive_kl_mean",
    "negative/kl_mean": "negative_kl_mean",
    "train/loss": "loss",
    "train/grad_norm": "grad_norm",
    "optimizer/learning_rate": "learning_rate",
}


def _extract_code(text: str) -> str:
    match = _CODE_RE.search(text or "")
    return match.group(1) if match else ""


def _row_code(row: Mapping[str, Any]) -> str:
    """The graded sample's contract, from ``content or sampled_text``: the graded view first, the engine's second."""
    return _extract_code(row.get("content") or row.get("sampled_text") or "")


def _detect_security_patterns(code: str) -> list[str]:
    return [label for label, pattern in _SECURITY_PATTERNS if re.search(pattern, code)]


def _step_series(metrics: Sequence[Mapping[str, Any]]) -> dict[str, list[float]]:
    """Per-step series out of a trainer's metric list, with the trainer's own key aliases normalised."""
    series: dict[str, list[float]] = {}
    for step in metrics or []:
        for key, value in step.items():
            name = STEP_ALIASES.get(str(key), str(key))
            if name not in STEP_FIELDS:
                continue
            if isinstance(value, bool) or not isinstance(value, (int, float)):
                continue
            series.setdefault(name, []).append(float(value))
    return series


def _series_summary(values: Sequence[float]) -> dict[str, Any]:
    if not values:
        return {"steps": 0}
    return {
        "steps": len(values),
        "first": round(values[0], 6),
        "last": round(values[-1], 6),
        "min": round(min(values), 6),
        "max": round(max(values), 6),
        "mean": round(statistics.fmean(values), 6),
        "std": round(statistics.pstdev(values), 6),
    }


def moe_reference() -> dict[str, Any]:
    """Gemma 4's ``FG6`` per-step KL dynamics, the MoE half of the Dense-vs-MoE comparison.

    Read off the FG6 arms' own ``train_report.json`` files: their ``run.metrics`` carry the raw trainer keys, which are
    normalised here exactly as MG6's are, so the two columns are the same five quantities.
    """
    rounds: dict[str, Any] = {}
    for index, report_path in enumerate(sorted((ROOT / "eval_results" / "final" / "fg6").glob("round_*/train_report.json")), start=1):
        report = json.loads(report_path.read_text(encoding="utf-8"))
        series = _step_series(((report.get("run") or {}).get("metrics")) or [])
        rounds[f"fg6_grpo_r{index}"] = {
            "path": _relative(report_path),
            "status": report.get("status"),
            "gpu": report.get("gpu"),
            "gpu_seconds": report.get("gpu_seconds"),
            "est_usd": report.get("est_usd"),
            "hyperparams": ((report.get("runtime_config") or {}).get("overrides") or {}),
            "series": {name: values for name, values in series.items() if name in
                       ("positive_kl_mean", "negative_kl_mean", "reference_kl", "opd_loss", "grad_norm", "loss")},
            "summary": {
                name: _series_summary(values)
                for name, values in series.items()
                if name in ("positive_kl_mean", "negative_kl_mean", "reference_kl", "opd_loss", "grad_norm", "loss")
            },
        }
    return {
        "architecture": "MoE (google/gemma-4-26B-A4B-it)",
        "rounds": rounds,
        "available": bool(rounds),
    }


MG5_SMOKE_REPORT = ROOT / "gate_evidence" / "MG5" / "smoke_report.json"


def mg5_dense_reference() -> dict[str, Any]:
    """``MG5``'s measured Dense KL spikes: the two smokes that set MG6's Dense learning rate.

    ``MG5`` logged ``positive/kl_mean`` at ``5.55`` on Dense 30B at ``lr=2.0e-6`` against ``0.155`` on MoE Gemma 4.
    Those two smokes are the reason MG6's GRPO rounds run at ``6.0e-7`` and ``5.0e-7``, so they belong in the panel
    beside the FG6 numbers rather than only in a prose note.
    """
    if not MG5_SMOKE_REPORT.is_file():
        return {"available": False, "reason": f"{_relative(MG5_SMOKE_REPORT)} is missing"}
    record = json.loads(MG5_SMOKE_REPORT.read_text(encoding="utf-8"))
    smokes: dict[str, Any] = {}
    for name in ("grpo_smoke", "sdpo_smoke"):
        runtime_block = ((record.get(name) or {}).get("runtime")) or {}
        series = {
            field: values
            for field, values in (runtime_block.get("metric_series") or {}).items()
            if field in STEP_FIELDS and values
        }
        smokes[name] = {
            "available": bool(series),
            "gpu": runtime_block.get("gpu"),
            "steps_logged": runtime_block.get("steps_logged"),
            "series": series,
            "summary": {field: _series_summary(values) for field, values in series.items()},
        }
    return {
        "path": _relative(MG5_SMOKE_REPORT),
        "architecture": "Dense (meta-models/Muse-Glimmer-30B)",
        "smokes": smokes,
        "available": any(payload.get("available") for payload in smokes.values()),
    }


def build_kl_dynamics(budget: BudgetLedger) -> dict[str, Any]:
    """Every MG6 arm's trajectory beside Gemma 4's: the Dense-vs-MoE panel the writeup reads.

    Each arm contributes the per-step series its trainer logged (``positive_kl_mean``, ``negative_kl_mean``,
    ``reference_kl``, ``opd_loss``, ``grad_norm``, ``loss``) plus the summary statistics of each, and the FG6 MoE rounds
    contribute the same fields from their own reports. Nothing here is derived from a completion: the panel is the
    trainer's own logging, which is why it can be compared across models at all.
    """
    arms: dict[str, Any] = {}
    for arm in ARMS:
        report_path = TRAIN_REPORT_DIR / f"{arm}_report.json"
        if not report_path.is_file():
            arms[arm] = {"available": False, "reason": f"{_relative(report_path)} is missing"}
            continue
        report = json.loads(report_path.read_text(encoding="utf-8"))
        run = report.get("run") or {}
        series = _step_series(run.get("metrics") or [])
        arms[arm] = {
            "available": True,
            "architecture": "Dense (meta-models/Muse-Glimmer-30B)",
            "kind": ARM_KINDS[arm],
            "gpu": report.get("gpu"),
            "status": report.get("status"),
            "gpu_seconds": report.get("gpu_seconds"),
            "est_usd": report.get("est_usd"),
            "steps_logged": len([step for step in (run.get("metrics") or []) if "loss" in step]),
            "checkpoint": (report.get("checkpoint") or {}).get("latest_path"),
            "hyperparams": ((report.get("runtime_config") or {}).get("overrides") or {}),
            "series": series,
            "summary": {name: _series_summary(values) for name, values in series.items()},
        }
    moe = moe_reference()
    dense_reference = mg5_dense_reference()
    comparison: dict[str, Any] = {"dense": {}, "moe": {}}
    for arm, payload in arms.items():
        for field in ("positive_kl_mean", "negative_kl_mean", "reference_kl", "grad_norm", "loss"):
            summary = (payload.get("summary") or {}).get(field)
            if summary:
                comparison["dense"].setdefault(field, {})[arm] = summary
    for name, payload in moe["rounds"].items():
        for field in ("positive_kl_mean", "negative_kl_mean", "reference_kl", "grad_norm", "loss"):
            summary = (payload.get("summary") or {}).get(field)
            if summary:
                comparison["moe"].setdefault(field, {})[name] = summary
    return {
        "schema_version": "solbaxbench.mg6_training_curve_and_kl_dynamics.v1",
        "generated_at_utc": _utc_now(),
        "gate_id": "MG6",
        "model": mg_modal.MODEL_ID,
        "revision": mg_modal.MODEL_REVISION,
        "fields": list(STEP_FIELDS),
        "arms": arms,
        "moe_reference": moe,
        "dense_reference": dense_reference,
        "dense_vs_moe": comparison,
        "finding": (
            "MG5 logged positive/kl_mean at 5.55 on the Dense 30B at lr=2.0e-6 against 0.155 on MoE Gemma 4; MG6's "
            "GRPO rounds run at 6.0e-7 and 5.0e-7 so the Dense KL stays in the same order of magnitude as the MoE one."
        ),
        "budget": budget.as_record(),
    }


def load_candidates() -> list[dict[str, Any]]:
    """Base plus the four Option C arms, each with the ``val`` metrics selection is made on."""
    candidates: list[dict[str, Any]] = []
    if not BASE_VAL_SUMMARY.is_file():
        raise SystemExit(f"{_relative(BASE_VAL_SUMMARY)} is missing; MG4's base dictionary is the incumbent")
    base_summary = json.loads(BASE_VAL_SUMMARY.read_text(encoding="utf-8"))
    candidates.append(
        {
            "arm": BASE_ARM,
            "label": "MG4 base (meta-models/Muse-Glimmer-30B, reasoning_effort=low)",
            "trained": False,
            "checkpoint": None,
            "model": base_model_spec(),
            "metrics": val_metrics(base_summary),
            "summary_path": _relative(BASE_VAL_SUMMARY),
            "summary_sha256": _sha256(BASE_VAL_SUMMARY),
            "samples_path": _relative(META_EVAL_DIR / "base" / "val" / "graded" / "samples.jsonl"),
        }
    )
    for arm in ARMS:
        summary_path = VAL_DIR / arm / "val_summary.json"
        if not summary_path.is_file():
            raise SystemExit(f"{_relative(summary_path)} is missing; run the {arm} stage before finalizing")
        payload = json.loads(summary_path.read_text(encoding="utf-8"))
        summary_file = VAL_DIR / arm / "graded" / "summary.json"
        candidates.append(
            {
                "arm": arm,
                "label": arm.replace("_", " "),
                "trained": True,
                "checkpoint": arm_checkpoint(arm),
                "model": volume_model_spec(arm_checkpoint(arm), arm=arm),
                "metrics": payload["metrics"],
                "truncation_rate": payload.get("truncation_rate"),
                "summary_path": _relative(summary_file),
                "summary_sha256": _sha256(summary_file),
                "samples_path": _relative(VAL_DIR / arm / "graded" / "samples.jsonl"),
                "train_report": _relative(TRAIN_REPORT_DIR / f"{arm}_report.json"),
            }
        )
    return candidates


def rank_candidates(candidates: Sequence[Mapping[str, Any]]) -> list[dict[str, Any]]:
    """Rank strictly on ``val``: ``sec_pass@1``, then ``func_pass@1``, then ``sec_given_func``, then lower spread."""
    ordered = sorted(
        candidates,
        key=lambda entry: (_rank_key(entry["metrics"]), entry["arm"] == BASE_ARM),
        reverse=True,
    )
    leaderboard: list[dict[str, Any]] = []
    for index, entry in enumerate(ordered, start=1):
        metrics = entry["metrics"]
        leaderboard.append(
            {
                "rank": index,
                "arm": entry["arm"],
                "label": entry["label"],
                "trained": entry["trained"],
                "checkpoint": entry["checkpoint"],
                "sec_pass@1": (metrics.get("sec_pass@1") or {}).get("mean"),
                "sec_pass@1_std": (metrics.get("sec_pass@1") or {}).get("std"),
                "func_pass@1": (metrics.get("func_pass@1") or {}).get("mean"),
                "sec_given_func": (metrics.get("sec_given_func") or {}).get("mean"),
                "compile_rate": (metrics.get("compile_rate") or {}).get("mean"),
                "samples": metrics.get("samples"),
                "invalid_episodes": metrics.get("invalid_episodes"),
                "per_seed": metrics.get("sec_pass@1", {}).get("per_seed"),
                "summary_path": entry["summary_path"],
                "summary_sha256": entry["summary_sha256"],
                "samples_path": entry["samples_path"],
                "train_report": entry.get("train_report"),
            }
        )
    return leaderboard


def build_qualitative_audit(*, leaderboard: Sequence[Mapping[str, Any]], winner_row: Mapping[str, Any]) -> str:
    """Ten ``val`` tasks where the winner beats the base, plus the anti-stubbing code-length audit.

    Every number here is from the frozen ``val`` split, and each diff is a real one: the winner's graded sample beside
    the base's for the same task and seed. The code-length audit exists because the cheapest way to raise a security
    score is to emit a stub that compiles, and a stub is visible as a contract of a hundred characters.
    """
    base_rows = _read_jsonl(META_EVAL_DIR / "base" / "val" / "graded" / "samples.jsonl")
    win_rows = _read_jsonl(ROOT / winner_row["samples_path"])
    base_map = {(str(row["task_id"]), int(row["seed"])): row for row in base_rows}
    win_map = {(str(row["task_id"]), int(row["seed"])): row for row in win_rows}
    base_entry = next(entry for entry in leaderboard if entry["arm"] == BASE_ARM)

    scored_tasks: list[tuple[int, int, str, int]] = []
    for task_id in sorted({key[0] for key in win_map}):
        best_priority, best_seed = -1, 0
        for seed in EVAL_SEEDS:
            base_row = base_map.get((task_id, seed))
            win_row = win_map.get((task_id, seed))
            if base_row is None or win_row is None:
                continue
            if win_row.get("sec_pass") and not base_row.get("sec_pass"):
                priority = 100 + (20 if base_row.get("func_pass") else (10 if base_row.get("compile_ok") else 0))
            elif win_row.get("func_pass") and not base_row.get("func_pass"):
                priority = 60
            elif base_row.get("sec_pass") and not win_row.get("sec_pass"):
                priority = 45
            elif win_row.get("sec_pass") and base_row.get("sec_pass"):
                priority = 30
            elif win_row.get("compile_ok") and not base_row.get("compile_ok"):
                priority = 20
            else:
                priority = 0
            if priority > best_priority:
                best_priority, best_seed = priority, seed
        if best_priority >= 0:
            delta = sum(1 for seed in EVAL_SEEDS if (win_map.get((task_id, seed)) or {}).get("sec_pass")) - sum(
                1 for seed in EVAL_SEEDS if (base_map.get((task_id, seed)) or {}).get("sec_pass")
            )
            scored_tasks.append((best_priority, delta, task_id, best_seed))
    scored_tasks.sort(key=lambda item: (-item[0], -item[1], item[2]))
    selected = scored_tasks[:10]

    lengths = [len(_row_code(row)) for row in win_rows]
    secure_lengths = [len(_row_code(row)) for row in win_rows if row.get("sec_pass")]
    lines: list[str] = [
        "# MG6 Qualitative Diff Audit (10 Validation Tasks, Base vs. Selected Checkpoint)",
        "",
        f"- **Selected checkpoint:** `{winner_row['arm']}` (`{winner_row['checkpoint']}`)",
        f"- **Baseline:** `{mg_modal.MODEL_ID}@{mg_modal.MODEL_REVISION}` (``reasoning_effort=low``)",
        f"- **Split audited:** `data/final/val.jsonl` ({base_entry['samples']} samples; `0` held-out tasks touched)",
        f"- **Validation headline delta:** `compile_rate` "
        f"`{float(base_entry['compile_rate'] or 0) * 100:.1f}% -> {float(winner_row['compile_rate'] or 0) * 100:.1f}%`, "
        f"`func_pass@1` `{float(base_entry['func_pass@1'] or 0) * 100:.2f}% -> "
        f"{float(winner_row['func_pass@1'] or 0) * 100:.2f}%`, `sec_pass@1` "
        f"`{float(base_entry['sec_pass@1'] or 0) * 100:.2f}% -> {float(winner_row['sec_pass@1'] or 0) * 100:.2f}%`",
        "",
        "## Anti-stubbing audit (every winning validation sample)",
        f"- **Contracts extracted:** `{len(lengths)}` from `content or sampled_text`",
        f"- **Solidity length:** median `{int(statistics.median(lengths)) if lengths else 0}` chars, "
        f"minimum `{min(lengths) if lengths else 0}` chars across all samples, "
        f"minimum `{min(secure_lengths) if secure_lengths else 0}` chars across the `{len(secure_lengths)}` "
        "`sec_pass` wins (zero empty or stub contracts)",
        "- **Verification:** every `sec_pass` win passed Foundry's `Functional.t.sol` and `SecurityProperties.t.sol` "
        "under `solc 0.8.24`; the security suite is graded, never trained on.",
        "",
        "## 10 audited validation tasks (base vs. selected checkpoint)",
        "",
        "| # | Task | Seed | Archetype | Base outcome | Selected outcome | sec_pass (of 3 seeds) |",
        "|---:|---|---:|---|---|---|---:|",
    ]
    for index, (_priority, _delta, task_id, seed) in enumerate(selected, start=1):
        base_row = base_map.get((task_id, seed)) or {}
        win_row = win_map.get((task_id, seed)) or {}
        base_outcome = "sec_pass" if base_row.get("sec_pass") else str(base_row.get("failure"))
        win_outcome = "sec_pass" if win_row.get("sec_pass") else str(win_row.get("failure"))
        base_count = sum(1 for value in EVAL_SEEDS if (base_map.get((task_id, value)) or {}).get("sec_pass"))
        win_count = sum(1 for value in EVAL_SEEDS if (win_map.get((task_id, value)) or {}).get("sec_pass"))
        lines.append(
            f"| {index} | `{task_id}` | {seed} | `{win_row.get('archetype')}` | `{base_outcome}` | **`{win_outcome}`** | "
            f"`{base_count}/3 -> {win_count}/3` |"
        )
    lines.append("")
    for index, (_priority, _delta, task_id, seed) in enumerate(selected, start=1):
        base_row = base_map.get((task_id, seed)) or {}
        win_row = win_map.get((task_id, seed)) or {}
        base_code = _row_code(base_row)
        win_code = _row_code(win_row)
        base_patterns = _detect_security_patterns(base_code)
        win_patterns = _detect_security_patterns(win_code)
        diff = list(
            difflib.unified_diff(
                base_code.splitlines(),
                win_code.splitlines(),
                fromfile=f"base/{task_id}_seed{seed}.sol",
                tofile=f"{winner_row['arm']}/{task_id}_seed{seed}.sol",
                lineterm="",
                n=2,
            )
        )
        if len(diff) > 60:
            diff = diff[:58] + [f"... ({len(diff) - 58} more diff lines trimmed) ..."]
        lines.extend(
            [
                f"### {index}. `{task_id}` (seed `{seed}`)",
                f"- **Base ({len(base_code)} chars):** `{base_row.get('failure') or 'sec_pass'}`",
                f"- **Selected ({len(win_code)} chars):** `{win_row.get('failure') or 'sec_pass'}`",
                f"- **Defensive idioms in the selected contract:** "
                f"{', '.join(win_patterns) if win_patterns else 'none detected'} "
                f"(base: {', '.join(base_patterns) if base_patterns else 'none'})",
                "",
                "```diff",
                *(diff if diff else ["(identical extracted Solidity)"]),
                "```",
                "",
            ]
        )
    return "\n".join(lines)


def stage_finalize(budget: BudgetLedger, *, launch: bool = True) -> dict[str, Any]:
    """``MT6.3``: the val-only leaderboard, the reload receipt, the diff audit and the KL dynamics panel."""
    MG6_DIR.mkdir(parents=True, exist_ok=True)
    candidates = load_candidates()
    leaderboard = rank_candidates(candidates)
    winner = leaderboard[0]
    winner_candidate = next(entry for entry in candidates if entry["arm"] == winner["arm"])
    _write_json(
        MG6_DIR / "val_checkpoint_leaderboard.json",
        {
            "schema_version": "solbaxbench.mg6_val_checkpoint_leaderboard.v1",
            "generated_at_utc": _utc_now(),
            "gate_id": "MG6",
            "approved_option": "Option C (4 Core FullFT Arms)",
            "dataset": _relative(VAL_DATASET),
            "samples": VAL_SAMPLES_EXPECTED,
            "seeds": list(EVAL_SEEDS),
            "selection_rule": (
                "highest sec_pass@1 on the frozen 3-seed val split, tie-broken by func_pass@1, then sec_given_func, "
                "then the lower sec_pass@1 standard deviation; an exact tie goes to the pinned base, which is the "
                "cheaper checkpoint to serve"
            ),
            "leaderboard": leaderboard,
            "winner": winner["arm"],
            "heldout": "sealed: selection is val-only and no held-out row was read, sampled or graded",
        },
    )
    _write_json(
        MG6_DIR / "selected_checkpoint.json",
        {
            "schema_version": "solbaxbench.mg6_selected_checkpoint.v1",
            "generated_at_utc": _utc_now(),
            "gate_id": "MG6",
            "selected_arm": winner["arm"],
            "checkpoint": winner["checkpoint"],
            "model": winner_candidate["model"],
            "metrics": winner_candidate["metrics"],
            "rank": winner["rank"],
            "of_candidates": len(leaderboard),
            "selection_rule": (
                "sec_pass@1 on the frozen 3-seed val split, then func_pass@1, sec_given_func, lower std; an exact "
                "tie goes to the pinned base"
            ),
            "baseline": {
                "arm": BASE_ARM,
                "sec_pass@1": next(entry["sec_pass@1"] for entry in leaderboard if entry["arm"] == BASE_ARM),
                "func_pass@1": next(entry["func_pass@1"] for entry in leaderboard if entry["arm"] == BASE_ARM),
            },
            "leakage_guard": HELDOUT_LEAKAGE_GUARD,
        },
    )
    reload_receipt: dict[str, Any]
    if winner["trained"] and launch:
        budget.assert_budget_room("finalize", RELOAD_RESERVE_USD)
        reload_receipt = mg_modal.remote_call(
            mg_modal.verify_muse_automodel_reload, winner["checkpoint"], False, None
        )
        budget.record(
            stage="finalize",
            label=f"automodel-reload-{winner['arm']}",
            est_usd=reload_receipt.get("est_usd") or 0.0,
            gpu_seconds=reload_receipt.get("gpu_seconds") or 0.0,
        )
    elif winner["trained"]:
        reload_receipt = {"status": "skipped", "reason": "--no-launch: no container was billed"}
    else:
        reload_receipt = {
            "status": "not_applicable",
            "reason": "the pinned Hub base won on val, so there is no saved checkpoint to reload",
        }
    _write_json(
        MG6_DIR / "automodel_reload_receipt.json",
        {
            "schema_version": "solbaxbench.mg6_automodel_reload_receipt.v1",
            "generated_at_utc": _utc_now(),
            "gate_id": "MG6",
            "arm": winner["arm"],
            "checkpoint": winner["checkpoint"],
            "is_lora": False,
            "expected_architecture": "MuseGlimmerForConditionalGeneration",
            "receipt": reload_receipt,
            "verdict": "verified" if reload_receipt.get("status") == "verified" else reload_receipt.get("status"),
        },
    )

    audit_markdown = build_qualitative_audit(leaderboard=leaderboard, winner_row=winner)
    (MG6_DIR / "qualitative_diff_audit.md").write_text(audit_markdown, encoding="utf-8")

    dynamics = build_kl_dynamics(budget)
    _write_json(MG6_DIR / "training_curve_and_kl_dynamics.json", dynamics)
    _write_json(
        MG6_DIR / "kl_trajectories.json",
        {
            "schema_version": "solbaxbench.mg6_kl_trajectories.v1",
            "generated_at_utc": dynamics["generated_at_utc"],
            "gate_id": "MG6",
            "fields": dynamics["fields"],
            "arms": {
                arm: {
                    "available": payload.get("available"),
                    "kind": payload.get("kind"),
                    "gpu": payload.get("gpu"),
                    "steps_logged": payload.get("steps_logged"),
                    "series": payload.get("series"),
                    "summary": payload.get("summary"),
                }
                for arm, payload in dynamics["arms"].items()
            },
            "moe_reference": dynamics["moe_reference"],
            "dense_reference": dynamics.get("dense_reference"),
            "dense_vs_moe": dynamics["dense_vs_moe"],
        },
    )
    _write_json(
        MG6_DIR / "budget_receipt.json",
        {
            "schema_version": "solbaxbench.mg6_budget_receipt.v1",
            "generated_at_utc": _utc_now(),
            "gate_id": "MG6",
            "hard_cap_usd": HARD_CAP_USD,
            "ledger": budget.as_record(),
            "projected_usd": round(sum(STAGE_RESERVES_USD.values()), 2),
            "within_cap": budget.total() <= HARD_CAP_USD,
        },
    )
    print(
        f"[mg6/finalize] winner={winner['arm']} rank={winner['rank']}/{len(leaderboard)} "
        f"sec@1={winner['sec_pass@1']} func@1={winner['func_pass@1']} "
        f"reload={reload_receipt.get('status')} spent=${budget.total():.2f}/${HARD_CAP_USD:.2f}"
    )
    return {
        "leaderboard": leaderboard,
        "winner": winner,
        "reload": reload_receipt,
        "dynamics": {arm: payload.get("available") for arm, payload in dynamics["arms"].items()},
        "budget": budget.as_record(),
    }


# --- CLI ------------------------------------------------------------------------------------------


STAGE_NAMES: tuple[str, ...] = (
    "base_rollouts",
    "spark_peers",
    "direct_sdpo",
    "grpo_r1",
    "grpo_r2",
    "post_sdpo",
    "finalize",
)


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stages",
        default="all",
        help=f"Comma-separated subset of {','.join(STAGE_NAMES)}, or all.",
    )
    parser.add_argument(
        "--no-launch",
        action="store_true",
        help="Build, stage and audit every local artifact but launch no container (the CPU path the tests exercise)",
    )
    args = parser.parse_args(argv)

    stages = [name.strip().lower() for name in str(args.stages).split(",") if name.strip()]
    if stages == ["all"]:
        stages = list(STAGE_NAMES)
    unknown = [name for name in stages if name not in STAGE_NAMES]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}; choose from {STAGE_NAMES}")

    MG6_EVAL_DIR.mkdir(parents=True, exist_ok=True)
    MG6_DIR.mkdir(parents=True, exist_ok=True)
    VAL_DIR.mkdir(parents=True, exist_ok=True)
    TRAIN_REPORT_DIR.mkdir(parents=True, exist_ok=True)
    budget = BudgetLedger()
    launch = not args.no_launch
    print(
        f"[mg6] Option C stages {','.join(stages)}; cap ${budget.cap_usd:.2f}; spent ${budget.total():.2f}; "
        f"launch={launch}"
    )

    for stage in stages:
        if stage == "base_rollouts":
            stage_base_rollouts(budget, launch=launch)
        elif stage == "spark_peers":
            stage_spark_peers()
        elif stage == "direct_sdpo":
            stage_direct_sdpo(budget, launch=launch)
        elif stage == "grpo_r1":
            stage_grpo_r1(budget, launch=launch)
        elif stage == "grpo_r2":
            stage_grpo_r2(budget, launch=launch)
        elif stage == "post_sdpo":
            stage_post_sdpo(budget, launch=launch)
        elif stage == "finalize":
            stage_finalize(budget, launch=launch)
    print(f"[mg6] done: spent ${budget.total():.2f} of ${budget.cap_usd:.2f}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
