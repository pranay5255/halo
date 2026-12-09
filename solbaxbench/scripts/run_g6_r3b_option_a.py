"""G6 Round 3b Option A: a gentle FullFT polish and a 0.70/0.30 weight soup, both from cached artifacts.

    PYTHONPATH=. .venv/bin/python -m scripts.run_g6_r3b_option_a --stages all

Round 3 trained the hardest curriculum the gate has (168 prompts, 121 Goldilocks groups) and its 3-seed validation
came back *below* Round 2 on every metric: ``sec_pass@1 29.63%`` against ``40.74%``, ``func_pass@1 35.19%`` against
``51.85%``. That is what too much gradient on too little data looks like -- Round 3 moved the weights far further than
Round 2 -- so Option A asks whether the round-3 data has value at a gentler step size, and whether the two
checkpoints' behaviour can be averaged.

Two arms, and nothing new to pay for except the GPU minutes they need:

    r3b_fullft        warm start from ``g6-fullft-round-2/checkpoint-26``, the *same cached* Round 3 rollouts
                      filtered to the 107 groups with at least 2 compiling completions, trained 1 epoch at
                      lr 6.0e-07 with ``kl_beta 0.12`` -- a quarter of Round 3's learning rate and half again its
                      KL leash
    r2_r3_soup_70_30  ``0.70 * checkpoint-26 + 0.30 * checkpoint-31``, shard by shard in float32 on a Modal CPU
                      container; no training, no rollout, no White Circle

Zero new rollouts and zero White Circle events: the training reward is the cached Round 3 file, and the only GPU
stages are the polish run and two 3-seed validation sessions. ``data/heldout.jsonl``,
``eval_results/base/heldout*`` and ``extensions/realworld/`` are never opened.

Budget: every paid stage goes through ``scripts.run_g6_round.BudgetLedger`` with ``round_index=3`` (the gate's own
``$50.00`` cap), and Option A additionally refuses to launch anything that would take its own spend past
``$6.50`` -- measured from the ledger's entries whose label belongs to this option, so a retry never double-counts.

Stages:

    dataset  filter ``data/offline_grpo_round_3.jsonl`` to ``data/offline_grpo_round_3b.jsonl``   ($0, host CPU)
    train    one Modal H200:4 FullFT run of the polish arm, then its guardrails metrics          (~$2.60-3.30)
    merge    the CPU weight soup, then its receipt                                                (~$0.10-0.25)
    val      three-seed ``data/val.jsonl`` for both new arms, graded by local Foundry             (~$0.90)
    report   ``gate_evidence/G6/r3b_option_a_comparison.md`` from artifacts on disk                ($0)
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
import sys
import time
from typing import Any, Iterable, Mapping, Sequence

from scripts import halo_config_schema as schema
from scripts import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
R3_DATASET = ROOT / "data" / "offline_grpo_round_3.jsonl"
R3_DATASET_SHA256 = "01dd4e40f17841940a35fb146fe09ec13f8219531a02ed041eaf32426aa92743"
R3_GROUPS = 121
R3_COMPLETIONS = 1040
R3B_DATASET = ROOT / "data" / "offline_grpo_round_3b.jsonl"
R3B_DATASET_REMOTE = "/mnt/halo/solbaxbench/data/offline_grpo_round_3b.jsonl"
R3B_GROUPS = 107
R3B_COMPLETIONS = 904
VAL_DATASET = ROOT / "data" / "val.jsonl"
ROUNDS_DIR = ROOT / "eval_results" / "g6_rounds"
VAL_DIR = ROOT / "eval_results" / "g6_val"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G6"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
FULLFT_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"
ROUND_3_ROLLOUTS = ROUNDS_DIR / "round_3" / "rollout_combined.jsonl"
ROUND_3_META = ROUNDS_DIR / "round_3" / "dataset_meta.json"
ROUND_3B_DIR = ROUNDS_DIR / "round_3b"

R2_CHECKPOINT = "/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26"
R3_CHECKPOINT = "/mnt/halo/checkpoints/g6-fullft-round-3/checkpoint-31"
SOUP_PARENT = "/mnt/halo/checkpoints/g6-soup-r2-70-r3-30"
SOUP_CHECKPOINT = f"{SOUP_PARENT}/checkpoint-soup"
R3B_OUTPUT_DIR = "/mnt/halo/checkpoints/g6-fullft-round-3b"
SOUP_LEFT_WEIGHT = 0.70
SOUP_RIGHT_WEIGHT = 0.30

COMPILING_REWARD_FLOOR = 0.25
MIN_COMPILING = 2
VAL_PROMPTS = 18
VAL_SEEDS = (0, 1, 2)
VAL_SAMPLES = VAL_PROMPTS * len(VAL_SEEDS)
TRUNCATION_LIMIT = 8
MIN_MEAN_COMPLETION_TOKENS = 200
KL_MEAN_MAX = 0.50
VAL_CONCURRENCY = 24
VAL_MAX_MODEL_LEN = 12288
VAL_MAX_NUM_SEQS = 64
TRAIN_NPROC = 4
TRAIN_WALL_CLOCK_SECONDS = 860
TRAIN_FUNCTION_TIMEOUT_SECONDS = 1000

GATE_CAP_USD = 50.0
OPTION_A_CAP_USD = 6.5
# The labels this option's own stages write. Anything else in the ledger (Rounds 1-3, the R1b comparison, the reload
# check of the previously selected checkpoint) is inherited spend, not Option A's.
OPTION_A_LABEL_PREFIXES = ("g6-fullft-round-3b", "g6-r3b-", "g6-r2-r3-soup")
# The reserve each stage holds back against the option ceiling before it launches. The gate-level reserve stays the
# runner's own bounded worst case, so the $50 cap is guarded strictly and the $6.50 option ceiling honestly.
OPTION_A_RESERVE_USD = {"train": 4.8, "merge": 0.4, "val": 0.6}
GATE_STAGE_RESERVE_USD = {"train": 5.544, "merge": 0.0, "val": 1.5}

# The reviewed Round 3b values, applied as runtime overrides. Neither pinned YAML is written: the G4/G5 hashes in
# ``gates.json`` must keep resolving, so Rounds 2/3 already render a copy and Round 3b does the same.
R3B_TRAIN_OVERRIDES: dict[str, Any] = {
    "model_name_or_path": R2_CHECKPOINT,
    "dataset": [R3B_DATASET_REMOTE],
    "output_dir": R3B_OUTPUT_DIR,
    "loss_type": "grpo",
    "best_completion_emphasis": 2.0,
    "num_train_epochs": 1.0,
    "learning_rate": 6.0e-7,
    "kl_beta": 0.12,
    "warmup_steps": 2,
    "gradient_accumulation_steps": 8,
    "test_size": 0.05,
    "seed": 0,
    "save_strategy": "epoch",
    "save_steps": 500,
    "save_total_limit": 1,
    "logging_steps": 1,
}
# A local checkpoint path has no Hub revision; writing ``model_revision: null`` would be a YAML null Halo has to
# interpret, so the key is dropped exactly as Rounds 2 and 3 dropped it.
R3B_DROP_KEYS: tuple[str, ...] = ("model_revision",)


class GuardrailViolation(RuntimeError):
    """An Option A abort condition: the run stops and the refusal is recorded rather than smoothed over."""


# --- Small file helpers --------------------------------------------------------------------------


def load_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def write_jsonl(path: Path, rows: Iterable[Mapping[str, Any]]) -> int:
    path.parent.mkdir(parents=True, exist_ok=True)
    count = 0
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
            count += 1
    return count


def write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def read_json(path: Path) -> dict[str, Any]:
    if not path.is_file():
        return {}
    return json.loads(path.read_text(encoding="utf-8"))


def sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def relative_to_root(path: Path) -> str:
    try:
        return str(Path(path).relative_to(ROOT))
    except ValueError:
        return str(path)


def utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def gpu_module():
    """The Modal runner, imported only when a stage needs the volume or a GPU."""
    from scripts import modal_g6_runner

    return modal_g6_runner


def soup_module():
    from scripts import modal_g6_soup

    return modal_g6_soup


def g6_module():
    from scripts import run_g6_round

    return run_g6_round


# --- Volume access (host side, no container) ------------------------------------------------------


def _missing(error: Exception) -> bool:
    return type(error).__name__ in {"NotFoundError", "FileNotFoundError", "IsADirectoryError"}


def volume_bytes(path: str) -> bytes | None:
    rel = gpu_module().volume_relative(path)
    try:
        return b"".join(gpu_module().volume.read_file(rel))
    except Exception as error:  # noqa: BLE001 - a missing entry is the answer, not a crash
        if _missing(error):
            return None
        raise


def volume_rows(path: str) -> list[dict[str, Any]]:
    payload = volume_bytes(path)
    if not payload:
        return []
    rows: list[dict[str, Any]] = []
    for line in payload.decode("utf-8", errors="replace").splitlines():
        if not line.strip():
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:  # pragma: no cover - a row cut mid-write by a killed session
            continue
    return rows


def prompt_digest(prompt: Sequence[Mapping[str, Any]]) -> str:
    """A stable identity for one rendered prompt: the exact bytes Halo trains on, hashed."""
    return sha256_bytes(json.dumps(list(prompt), sort_keys=True).encode("utf-8"))


def load_task_identity(path: Path = ROUND_3_ROLLOUTS) -> dict[str, dict[str, Any]]:
    """Map every Round 3 prompt digest to the task it came from, so the filter can name what it keeps.

    The cached GRPO file carries only ``prompt``/``completions``/``rewards`` -- no task id -- which is exactly why the
    firewall has to come from outside it: the round-3 rollout record knows which task and which split each prompt
    belongs to, and a group that cannot be identified is refused rather than trained on.
    """
    identity: dict[str, dict[str, Any]] = {}
    if not path.is_file():
        return identity
    for group in load_jsonl(path):
        if not group.get("prompt"):
            continue
        identity[prompt_digest(group["prompt"])] = {
            "task_id": group.get("task_id"),
            "archetype": group.get("archetype"),
            "split": group.get("split"),
        }
    return identity


def load_completion_tokens(path: Path = ROUND_3_ROLLOUTS) -> dict[str, list[int]]:
    """Completion lengths per prompt digest, read off the rollouts that produced the cached rewards."""
    lengths: dict[str, list[int]] = {}
    if not path.is_file():
        return lengths
    for group in load_jsonl(path):
        if not group.get("prompt"):
            continue
        lengths[prompt_digest(group["prompt"])] = [
            len(completion.get("token_ids") or []) for completion in group.get("completions") or []
        ]
    return lengths


# --- Budget ---------------------------------------------------------------------------------------


def option_a_entries(ledger) -> list[dict[str, Any]]:
    """This option's own ledger entries, identified by the labels its stages write."""
    return [
        entry
        for entry in ledger.all_entries()
        if str(entry.get("label") or "").startswith(OPTION_A_LABEL_PREFIXES)
    ]


def option_a_spend(ledger) -> float:
    return round(sum(float(entry.get("est_usd") or 0.0) for entry in option_a_entries(ledger)), 4)


def option_a_assert(ledger, stage: str) -> dict[str, Any]:
    """Refuse a stage that could take Option A's own spend past its ``$6.50`` ceiling."""
    spend = option_a_spend(ledger)
    reserve = OPTION_A_RESERVE_USD[stage]
    if spend + reserve > OPTION_A_CAP_USD:
        raise GuardrailViolation(
            f"Option A stage {stage}: ${spend:.2f} already spent + ${reserve:.2f} reserved would cross the "
            f"${OPTION_A_CAP_USD:.2f} option ceiling; refusing to launch"
        )
    gate_spend = ledger.total()
    return {
        "option_a_spend_usd": spend,
        "option_a_reserve_usd": reserve,
        "option_a_ceiling_usd": OPTION_A_CAP_USD,
        "cumulative_g6_usd": gate_spend,
        "gate_cap_usd": ledger.cap_usd,
        "remaining_gate_usd": round(ledger.cap_usd - gate_spend, 4),
    }


def record_spend(ledger, *, stage: str, label: str, report: Mapping[str, Any]) -> dict[str, Any] | None:
    if report.get("est_usd") is None:
        return None
    return ledger.record(
        round_index=3,
        stage=stage,
        label=label,
        est_usd=float(report["est_usd"]),
        gpu_seconds=float(report.get("gpu_seconds") or 0.0),
    )


# --- Stage: dataset filter -----------------------------------------------------------------------


def reward_stats(values: Sequence[float]) -> dict[str, Any]:
    """The distribution of one reward column, so the filter's effect is readable without the file."""
    data = [float(value) for value in values]
    if not data:
        return {"count": 0}
    histogram: dict[str, int] = {}
    for value in data:
        low = min(3, int(value * 2)) / 2
        bucket = f"{low:.1f}-{low + 0.5:.1f}"
        histogram[bucket] = histogram.get(bucket, 0) + 1
    return {
        "count": len(data),
        "mean": round(statistics.fmean(data), 6),
        "median": round(statistics.median(data), 6),
        "min": round(min(data), 6),
        "max": round(max(data), 6),
        "zero_reward_count": sum(1 for value in data if value == 0.0),
        "histogram": dict(sorted(histogram.items())),
    }


def compiling_count(row: Mapping[str, Any], *, reward_floor: float = COMPILING_REWARD_FLOOR) -> int:
    """How many of a group's completions carry a reward at or above the compiling rung."""
    return sum(1 for reward in row.get("rewards") or [] if float(reward) >= float(reward_floor))


def filter_round3_dataset(
    rows: Sequence[Mapping[str, Any]],
    *,
    identity: Mapping[str, Mapping[str, Any]],
    min_compiling: int = MIN_COMPILING,
    reward_floor: float = COMPILING_REWARD_FLOOR,
    allowed_task_ids: Sequence[str] | None = None,
    eval_family_ids: Sequence[str] = (),
    expected_groups: int | None = None,
    expected_completions: int | None = None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Keep the groups with at least ``min_compiling`` compiling completions, and prove nothing else got in.

    The filter is the whole point of Round 3b: Round 3's gradient was dominated by groups where almost nothing
    compiled, and a group with fewer than two compiling completions teaches Halo only that its prompt is hard.
    Everything else is the firewall -- every group must be identified, must belong to the round-3 curriculum, must
    not be a held-out row, and must not come from the eval-only real-world extension.

    Returns the kept rows and the report; the caller writes the report, so the arithmetic here stays testable.
    """
    if min_compiling < 1:
        raise GuardrailViolation(f"min_compiling {min_compiling} would keep groups with no compiling completion")
    allowed = set(allowed_task_ids or ())
    families = {str(family) for family in eval_family_ids}
    kept: list[dict[str, Any]] = []
    dropped: list[dict[str, Any]] = []
    for index, row in enumerate(rows):
        digest = prompt_digest(row.get("prompt") or [])
        task = identity.get(digest) or {}
        task_id = str(task.get("task_id") or "")
        archetype = str(task.get("archetype") or "")
        split = str(task.get("split") or "")
        compiling = compiling_count(row, reward_floor=reward_floor)

        # The firewalls run on every row, kept or dropped: a contaminated group must fail the stage, not merely be
        # filtered, because its presence means the cached file is not the one the gate approved.
        if not task_id:
            raise GuardrailViolation(
                f"row {index}: prompt {digest[:12]} is not in the round-3 rollout record, so its task cannot be "
                "proven to be a training task; refusing to filter a dataset of unknown provenance"
            )
        if "heldout" in split.lower() or "heldout" in task_id.lower():
            raise GuardrailViolation(f"row {index} ({task_id}): held-out split reached the Round 3b filter")
        if archetype in families or any(task_id.startswith(f"{family}-") for family in families):
            raise GuardrailViolation(
                f"row {index} ({task_id}): eval-only real-world family {archetype or '<unknown>'} reached the "
                "Round 3b filter"
            )
        if allowed and task_id not in allowed:
            raise GuardrailViolation(
                f"row {index} ({task_id}): not one of the {len(allowed)} tasks the round-3 curriculum included"
            )

        if compiling >= min_compiling:
            kept.append(dict(row))
        else:
            dropped.append(
                {
                    "task_id": task_id,
                    "archetype": archetype,
                    "compiling_completions": compiling,
                    "completions": len(row.get("completions") or []),
                    "max_reward": round(max((float(value) for value in row.get("rewards") or [0.0]), default=0.0), 6),
                }
            )

    kept_completions = sum(len(row.get("completions") or []) for row in kept)
    if expected_groups is not None and len(kept) != int(expected_groups):
        raise GuardrailViolation(
            f"the filter kept {len(kept)} groups, the reviewed dataset holds {int(expected_groups)}"
        )
    if expected_completions is not None and kept_completions != int(expected_completions):
        raise GuardrailViolation(
            f"the filter kept {kept_completions} completions, the reviewed dataset holds {int(expected_completions)}"
        )
    before = [float(value) for row in rows for value in row.get("rewards") or []]
    after = [float(value) for row in kept for value in row.get("rewards") or []]
    report = {
        "min_compiling": min_compiling,
        "reward_floor": reward_floor,
        "before": {
            "groups": len(rows),
            "completions": sum(len(row.get("completions") or []) for row in rows),
            "rewards": reward_stats(before),
        },
        "after": {
            "groups": len(kept),
            "completions": kept_completions,
            "rewards": reward_stats(after),
        },
        "dropped_groups": sorted(dropped, key=lambda entry: (entry["compiling_completions"], entry["task_id"])),
        "dropped_group_count": len(dropped),
        "compiling_completions_before": sum(compiling_count(row, reward_floor=reward_floor) for row in rows),
        "compiling_completions_after": sum(compiling_count(row, reward_floor=reward_floor) for row in kept),
    }
    return kept, report


def stage_dataset() -> dict[str, Any]:
    """Filter the cached Round 3 file on the host: no GPU, no API, no new rollout."""
    g6 = g6_module()
    g6.assert_not_heldout(R3_DATASET)
    if not R3_DATASET.is_file():
        raise SystemExit(f"{R3_DATASET} does not exist")
    source_sha = sha256_file(R3_DATASET)
    if source_sha != R3_DATASET_SHA256:
        raise GuardrailViolation(
            f"{relative_to_root(R3_DATASET)} hashes to {source_sha}, the approved Round 3 dataset is "
            f"{R3_DATASET_SHA256}: refusing to filter a different file"
        )
    rows = load_jsonl(R3_DATASET)
    if len(rows) != R3_GROUPS:
        raise GuardrailViolation(f"{relative_to_root(R3_DATASET)} holds {len(rows)} groups, expected {R3_GROUPS}")
    identity = load_task_identity()
    if not identity:
        raise GuardrailViolation(
            f"{relative_to_root(ROUND_3_ROLLOUTS)} is missing: without it no group can be tied to a training task, "
            "so the held-out firewall cannot be proven"
        )
    meta = read_json(ROUND_3_META)
    allowed = list(meta.get("included_task_ids") or [])
    if len(allowed) != R3_GROUPS:
        raise GuardrailViolation(
            f"{relative_to_root(ROUND_3_META)} lists {len(allowed)} included tasks, expected {R3_GROUPS}"
        )
    kept, report = filter_round3_dataset(
        rows,
        identity=identity,
        min_compiling=MIN_COMPILING,
        reward_floor=COMPILING_REWARD_FLOOR,
        allowed_task_ids=allowed,
        eval_family_ids=sorted(g6.eval_extension_family_ids()),
        expected_groups=R3B_GROUPS,
        expected_completions=R3B_COMPLETIONS,
    )
    write_jsonl(R3B_DATASET, kept)
    written_sha = sha256_file(R3B_DATASET)
    payload = {
        "schema_version": "solbaxbench.g6_r3b_dataset_filter.v1",
        "generated_at_utc": utc_now(),
        "source": {
            "path": relative_to_root(R3_DATASET),
            "sha256": source_sha,
            "groups": R3_GROUPS,
            "completions": R3_COMPLETIONS,
        },
        "output": {
            "path": relative_to_root(R3B_DATASET),
            "sha256": written_sha,
            "bytes": R3B_DATASET.stat().st_size,
            "groups": report["after"]["groups"],
            "completions": report["after"]["completions"],
        },
        "remote": {"path": R3B_DATASET_REMOTE, "uploaded_by": "stage train"},
        "rule": (
            f"keep a group when at least {MIN_COMPILING} of its completions carry reward >= {COMPILING_REWARD_FLOOR} "
            "(the compiling rung of the four-rung reward)"
        ),
        "before": report["before"],
        "after": report["after"],
        "dropped_groups": report["dropped_groups"],
        "dropped_group_count": report["dropped_group_count"],
        "compiling_completions_before": report["compiling_completions_before"],
        "compiling_completions_after": report["compiling_completions_after"],
        "reward_delta": {
            "mean": round(report["after"]["rewards"]["mean"] - report["before"]["rewards"]["mean"], 6),
            "median": round(report["after"]["rewards"]["median"] - report["before"]["rewards"]["median"], 6),
            "zero_reward_count": report["before"]["rewards"]["zero_reward_count"]
            - report["after"]["rewards"]["zero_reward_count"],
        },
        "firewall": {
            "heldout_rows": 0,
            "eval_extension_rows": 0,
            "unidentified_rows": 0,
            "allowed_task_ids": len(allowed),
            "identity_source": relative_to_root(ROUND_3_ROLLOUTS),
            "note": (
                "Every group is resolved to its task through the round-3 rollout record; a group whose task cannot "
                "be resolved, is a held-out row, or belongs to an eval-only real-world family fails the stage "
                "instead of being filtered out."
            ),
        },
        "cost": {"rollouts": 0, "whitecircle_events": 0, "gpu_seconds": 0, "usd": 0.0},
        "heldout_opened": False,
        "eval_extension_opened": False,
        "train_split_sampled": False,
    }
    write_json(EVIDENCE_DIR / "r3b_dataset_filter.json", payload)
    print(
        f"[dataset] kept {payload['output']['groups']} of {R3_GROUPS} groups "
        f"({payload['output']['completions']} of {R3_COMPLETIONS} completions); mean reward "
        f"{payload['before']['rewards']['mean']} -> {payload['after']['rewards']['mean']}; "
        f"sha256 {written_sha[:12]}..."
    )
    return payload


# --- Stage: training ----------------------------------------------------------------------------


def training_overrides() -> dict[str, Any]:
    """The reviewed Round 3b override set, exactly as rendered into the runtime YAML."""
    return json.loads(json.dumps(R3B_TRAIN_OVERRIDES))


def render_and_audit(overrides: Mapping[str, Any]) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """Render the runtime YAML from the pinned FullFT file and audit every key against Halo's own schema."""
    text, rendered = gpu_module().render_runtime_config(
        FULLFT_CONFIG.read_text(encoding="utf-8"),
        overrides,
        source_name=FULLFT_CONFIG.name,
        drop_keys=R3B_DROP_KEYS,
    )
    import tempfile

    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "r3b_fullft_runtime.yaml"
        path.write_text(text, encoding="utf-8")
        audit = schema.audit_config_file(path)
    unknown = audit.get("unknown_keys") or []
    if unknown:
        raise GuardrailViolation(f"r3b_fullft: the rendered config carries keys Halo does not declare: {unknown}")
    return text, rendered, audit


def retained_mean_completion_tokens(rows: Sequence[Mapping[str, Any]]) -> tuple[float | None, str]:
    """Mean completion length of the *retained* groups' rollouts, read from the engine's own token ids."""
    tokens = load_completion_tokens()
    lengths: list[int] = []
    for row in rows:
        lengths.extend(tokens.get(prompt_digest(row.get("prompt") or []), []))
    if lengths:
        return statistics.fmean(lengths), relative_to_root(ROUND_3_ROLLOUTS)
    return None, "unavailable"


def step_seconds(metrics: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    stamps = [float(row["seconds"]) for row in metrics if row.get("seconds") is not None]
    gaps = [round(later - earlier, 2) for earlier, later in zip(stamps, stamps[1:])]
    steps = gaps[1:] if len(gaps) > 1 else gaps
    return {
        "count": len(steps),
        "median": round(statistics.median(steps), 2) if steps else None,
        "max": round(max(steps), 2) if steps else None,
    }


def checkpoint_block(checkpoint: Mapping[str, Any]) -> dict[str, Any]:
    """The checkpoint claims Round 3b depends on, in the same shape as the passed rounds' guardrails."""
    delta = checkpoint.get("weight_delta") or {}
    tensors = list(delta.get("tensors") or [])
    attention = [entry for entry in tensors if ".self_attn." in str(entry.get("tensor"))]
    experts = [entry for entry in tensors if ".experts." in str(entry.get("tensor"))]
    return {
        "latest": checkpoint.get("latest_path") or checkpoint.get("latest"),
        "gathered_hf_checkpoint": bool(checkpoint.get("gathered_hf_checkpoint")),
        "checkpoints_saved": checkpoint.get("checkpoints"),
        "weight_delta": delta,
        "weights_updated": bool(delta.get("weights_updated")),
        "attention_changed": bool(delta.get("attention_changed")),
        "expert_changed": bool(delta.get("expert_changed")),
        "attention_delta_positive": bool(attention)
        and all(float(entry.get("delta_norm") or 0) > 0 for entry in attention),
        "expert_delta_positive": bool(experts) and all(float(entry.get("delta_norm") or 0) > 0 for entry in experts),
        "adapter": checkpoint.get("adapter"),
    }


def stage_train() -> dict[str, Any]:
    """One Modal ``H200:4`` FullFT run of the gentle polish, from the Round 2 checkpoint onto the cached rollouts."""
    train_run_path = ROUND_3B_DIR / "train_run.json"
    previous = read_json(train_run_path)
    if previous.get("status") == "succeeded" and (previous.get("run") or {}).get("exit_code") == 0:
        print(f"[train] {relative_to_root(train_run_path)} records a finished run, skipping")
        return previous

    if not R3B_DATASET.is_file():
        raise SystemExit(f"{relative_to_root(R3B_DATASET)} is missing: run --stages dataset first")
    g6 = g6_module()
    ledger = g6.BudgetLedger()
    g6.assert_not_heldout(R3B_DATASET)

    staged = gpu_module().upload_file(R3B_DATASET, R3B_DATASET_REMOTE)
    local_sha = sha256_file(R3B_DATASET)
    if staged["sha256"] != local_sha:
        raise GuardrailViolation(f"the staged dataset hashes to {staged['sha256']}, {local_sha} is on disk")
    remote_sha = sha256_bytes(volume_bytes(R3B_DATASET_REMOTE) or b"")
    if remote_sha != local_sha:
        raise GuardrailViolation(
            f"{R3B_DATASET_REMOTE} hashes to {remote_sha} on Modal Volume halo-runs, {local_sha} is on disk"
        )

    overrides = training_overrides()
    text, rendered, audit = render_and_audit(overrides)
    base = "/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/" + str(
        runtime.load_raw()["model"]["model_revision"]
    )
    plan = {
        "label": "g6-fullft-round-3b",
        "arm": "fullft",
        "round": 3,
        "round_tag": "3b",
        "mode": runtime.resolve_mode().name,
        "model": {"kind": "volume", "path": R2_CHECKPOINT, "served_name": "gemma4-26b-g6-r3b"},
        "dataset_remote": R3B_DATASET_REMOTE,
        "dataset_sha256": local_sha,
        "output_dir_remote": R3B_OUTPUT_DIR,
        "runtime_config_path": "/mnt/halo/solbaxbench/configs/g6-fullft-round-3b_runtime.yaml",
        "runtime_config_text": text,
        "runtime_config_overrides": overrides,
        "dropped_keys": list(R3B_DROP_KEYS),
        "config_pinned": {
            "path": relative_to_root(FULLFT_CONFIG),
            "sha256": sha256_file(FULLFT_CONFIG),
            "in_image": "/opt/solbaxbench/offline-grpo-nothink.yaml",
        },
        "base_snapshot": base,
        "log_remote": "/mnt/halo/logs/g6-fullft-round-3b.log",
        "nproc": TRAIN_NPROC,
        "wall_clock_seconds": TRAIN_WALL_CLOCK_SECONDS,
        "function_timeout_seconds": TRAIN_FUNCTION_TIMEOUT_SECONDS,
        "fresh": True,
    }
    write_json(
        ROUND_3B_DIR / "train_plan.json",
        {
            "schema_version": "solbaxbench.g6_r3b_train_plan.v1",
            "plan": {**plan, "runtime_config_text": None},
            "runtime_config_sha256": sha256_bytes(text.encode("utf-8")),
            "runtime_config_effective": rendered["effective"],
            "config_audit": audit,
            "staged_dataset": staged,
        },
    )

    budget = option_a_assert(ledger, "train")
    ledger.assert_can_spend("F", GATE_STAGE_RESERVE_USD["train"])
    print(
        f"[train] g6-fullft-round-3b on H200:{TRAIN_NPROC} from {R2_CHECKPOINT} over {R3B_GROUPS} groups "
        f"(lr 6e-07, 1 epoch, grpo, bce 2.0, kl 0.12): ${budget['option_a_spend_usd']:.2f} of the "
        f"${OPTION_A_CAP_USD:.2f} option ceiling, ${budget['cumulative_g6_usd']:.2f} of the ${GATE_CAP_USD:.2f} gate cap"
    )
    function = gpu_module().train_round.with_options(timeout=TRAIN_FUNCTION_TIMEOUT_SECONDS)
    try:
        report = gpu_module().remote_call(function, plan)
    except Exception as error:  # noqa: BLE001 - a call that raises returns no report, so charge its bound
        ledger.record(
            round_index=3,
            stage="F",
            label="g6-fullft-round-3b:aborted",
            est_usd=float(g6.bounded_gpu_cost_usd(TRAIN_FUNCTION_TIMEOUT_SECONDS)),
            gpu_seconds=float(TRAIN_FUNCTION_TIMEOUT_SECONDS),
        )
        raise GuardrailViolation(f"g6-fullft-round-3b: the training call failed: {type(error).__name__}: {error}")
    report["staged_dataset"] = staged
    report["train_overrides"] = overrides
    report["dropped_keys"] = list(R3B_DROP_KEYS)
    report["config_audit"] = audit
    write_json(train_run_path, report)
    record_spend(ledger, stage="F", label=plan["label"], report=report)
    if report.get("status") != "succeeded":
        raise GuardrailViolation(
            f"g6-fullft-round-3b did not succeed: {report.get('status')} / "
            f"{report.get('reason') or (report.get('log_tail') or '')[-1200:]}"
        )

    metrics = list((report.get("run") or {}).get("metrics") or [])
    write_jsonl(EVIDENCE_DIR / "r3b_fullft_metrics.jsonl", metrics)
    rows = load_jsonl(R3B_DATASET)
    mean_tokens, tokens_source = retained_mean_completion_tokens(rows)
    run = report.get("run") or {}
    guard = g6.check_train_guardrails(
        metrics, mean_completion_tokens=mean_tokens, min_completion_tokens=MIN_MEAN_COMPLETION_TOKENS
    )
    checkpoint = checkpoint_block(report.get("checkpoint") or {})
    guard.update(
        {
            "arm": "r3b_fullft",
            "title": "Round 3b Gentle FullFT Polish (1ep, 107 filtered groups, lr=6e-7, kl=0.12)",
            "label": plan["label"],
            "round": "3b",
            "exit_code": run.get("exit_code"),
            "timed_out": run.get("timed_out"),
            "wall_clock_seconds": run.get("wall_clock_seconds"),
            "peak_gpu_mib": (run.get("memory") or {}).get("peak_mib"),
            "peak_gpu_fraction": (run.get("memory") or {}).get("peak_fraction"),
            "step_seconds": step_seconds(metrics),
            "mean_completion_tokens_source": tokens_source,
            "checkpoint": checkpoint,
            "dataset": {
                "path": relative_to_root(R3B_DATASET),
                "sha256": local_sha,
                "groups": len(rows),
                "completions": sum(len(row.get("completions") or []) for row in rows),
            },
            "est_usd": report.get("est_usd"),
            "gpu_seconds": report.get("gpu_seconds"),
            "recorded_at_utc": utc_now(),
        }
    )
    guard["ok"] = bool(
        guard.get("ok")
        and checkpoint["gathered_hf_checkpoint"]
        and checkpoint["weights_updated"]
        and guard.get("exit_code") == 0
    )
    write_json(EVIDENCE_DIR / "r3b_fullft_guardrails.json", guard)
    print(
        f"[train] {guard['steps_logged']} steps, loss {guard['loss_first']} -> {guard['loss_last']}, "
        f"positive/kl max {guard['positive_kl_mean_max']}, negative/kl max {guard['negative_kl_mean_max']}, "
        f"grad_norm {guard['grad_norm_median']}/{guard['grad_norm_max']}, {report.get('gpu_seconds')}s "
        f"(~${report.get('est_usd')})"
    )
    print(
        f"  checkpoint {checkpoint['latest']} gathered={checkpoint['gathered_hf_checkpoint']} "
        f"weights_updated={checkpoint['weights_updated']} attention={checkpoint['attention_changed']} "
        f"expert={checkpoint['expert_changed']}"
    )
    if not guard["ok"]:
        raise GuardrailViolation(
            "r3b_fullft: guardrails failed "
            f"(kl_within_bounds={guard.get('kl_within_bounds')}, exit_code={guard.get('exit_code')}, "
            f"weights_updated={checkpoint['weights_updated']})"
        )
    return report


# --- Stage: weight soup -------------------------------------------------------------------------


def soup_plan() -> dict[str, Any]:
    """The merge the CPU container runs: two parents, their weights, one output directory."""
    return {
        "left": R2_CHECKPOINT,
        "right": R3_CHECKPOINT,
        "left_weight": SOUP_LEFT_WEIGHT,
        "right_weight": SOUP_RIGHT_WEIGHT,
        "output": SOUP_CHECKPOINT,
    }


def merge_receipt_path() -> Path:
    return EVIDENCE_DIR / "r2_r3_soup_merge_receipt.json"


def stage_merge() -> dict[str, Any]:
    """Blend Round 2 and Round 3 shard by shard on a Modal CPU container, then record what it cost."""
    receipt_path = merge_receipt_path()
    previous = read_json(receipt_path)
    soup = soup_module()
    if previous.get("ok") and soup.volume_entries(SOUP_CHECKPOINT):
        print(f"[merge] {relative_to_root(receipt_path)} records a finished merge on the volume, skipping")
        return previous

    g6 = g6_module()
    ledger = g6.BudgetLedger()
    plan = soup_plan()
    budget = option_a_assert(ledger, "merge")
    print(
        f"[merge] {SOUP_LEFT_WEIGHT} * {R2_CHECKPOINT} + {SOUP_RIGHT_WEIGHT} * {R3_CHECKPOINT} -> {SOUP_CHECKPOINT} "
        f"on Modal cpu={soup.MERGE_CPU} memory={soup.MERGE_MEMORY_MIB} MiB "
        f"(${budget['option_a_spend_usd']:.2f} of the ${OPTION_A_CAP_USD:.2f} option ceiling)"
    )
    receipt = soup.remote_merge(plan)
    write_json(receipt_path, receipt)
    record_spend(ledger, stage="M", label="g6-r2-r3-soup-merge", report=receipt)
    if not receipt.get("ok"):
        raise GuardrailViolation(f"the soup merge failed: {receipt.get('error')}")
    print(
        f"[merge] {receipt['tensors']} tensors over {len(receipt['shards'])} shards, "
        f"{receipt['output_gib']} GiB, {receipt['dtypes']}, max|soup-R2| {receipt['max_abs_diff_vs_left']:.6g}, "
        f"max|soup-R3| {receipt['max_abs_diff_vs_right']:.6g}, {receipt['elapsed_seconds']}s "
        f"(~${receipt['est_usd']})"
    )
    return receipt


# --- Stage: 3-seed validation -------------------------------------------------------------------


class ValArm:
    """One arm this option evaluates: its checkpoint, its val artifacts and its title."""

    def __init__(self, *, key: str, label: str, title: str, checkpoint: str, arm_type: str) -> None:
        self.key = key
        self.label = label
        self.title = title
        self.checkpoint = checkpoint
        self.arm_type = arm_type

    @property
    def val_summary(self) -> Path:
        return VAL_DIR / f"{self.key}_val_summary.json"

    @property
    def val_raw(self) -> Path:
        return VAL_DIR / f"{self.key}_val_raw.jsonl"

    @property
    def val_grader_input(self) -> Path:
        return VAL_DIR / f"{self.key}_val_grader_input_raw.jsonl"

    @property
    def val_grade_dir(self) -> Path:
        return VAL_DIR / self.key


VAL_ARMS: tuple[ValArm, ...] = (
    ValArm(
        key="r3b_fullft",
        label="g6-r3b-fullft-val-3seed",
        title="R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr=6e-7, kl=0.12)",
        checkpoint="",
        arm_type="fullft",
    ),
    ValArm(
        # The artifact stem the review packet names (`r2_r3_soup`); the arm id in the comparison is
        # `r2_r3_soup_70_30`, because there the weights are part of the identity.
        key="r2_r3_soup",
        label="g6-r2-r3-soup-val-3seed",
        title="R2/R3 Linear Weight Soup (0.70*R2 + 0.30*R3)",
        checkpoint=SOUP_CHECKPOINT,
        arm_type="fullft",
    ),
)
VAL_ARM_BY_KEY = {arm.key: arm for arm in VAL_ARMS}


def checkpoint_for(arm: ValArm) -> str:
    """The volume path to serve: the soup's fixed path, or the polish arm's recorded checkpoint."""
    if arm.checkpoint:
        return arm.checkpoint
    train = read_json(ROUND_3B_DIR / "train_run.json")
    latest = (train.get("checkpoint") or {}).get("latest_path") or (train.get("checkpoint") or {}).get("latest")
    if not latest:
        raise SystemExit(
            f"{relative_to_root(ROUND_3B_DIR / 'train_run.json')} records no merged checkpoint to evaluate"
        )
    return str(latest)


def val_jobs(task_ids: Sequence[str]) -> list[dict[str, Any]]:
    return [
        {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
        for seed in VAL_SEEDS
        for task_id in task_ids
    ]


def token_stats(rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """Completion length and turn-termination health for one arm's 54 validation answers."""
    from collections import Counter

    lengths = [len(row.get("token_ids") or []) for row in rows]
    finishes = Counter(str(row.get("finish_reason")) for row in rows)
    contents = [row.get("content") or "" for row in rows]
    close_codes = [content.count("</CODE>") for content in contents]
    total = len(rows)
    stopped = finishes.get("stop", 0)
    capped = finishes.get("length", 0)
    return {
        "rows": total,
        "mean_ctok": round(statistics.fmean(lengths), 2) if lengths else None,
        "median_ctok": statistics.median(lengths) if lengths else None,
        "min_ctok": min(lengths) if lengths else None,
        "max_ctok": max(lengths) if lengths else None,
        "stop": stopped,
        "length": capped,
        "other_finish_reasons": {key: value for key, value in finishes.items() if key not in ("stop", "length")},
        "stop_pct": round(100.0 * stopped / total, 2) if total else None,
        "truncated_pct": round(100.0 * capped / total, 2) if total else None,
        "multi_close_code_rows": sum(1 for count in close_codes if count > 1),
        "close_code_occurrences": sum(close_codes),
        "empty_rows": sum(1 for content in contents if not content.strip()),
    }


def stage_val(arm: ValArm) -> dict[str, Any]:
    """Serve one arm on ``data/val.jsonl`` at seeds 0,1,2 and grade every answer with local Foundry."""
    if arm.val_summary.is_file():
        print(f"[val/{arm.key}] {relative_to_root(arm.val_summary)} already written, skipping")
        return read_json(arm.val_summary)

    g6 = g6_module()
    ledger = g6.BudgetLedger()
    checkpoint = checkpoint_for(arm)
    val_rows = g6.load_split(VAL_DATASET)
    prompts = g6.prompts_of(val_rows)
    if len(prompts) != VAL_PROMPTS:  # pragma: no cover - the frozen split ships 18 rows
        raise SystemExit(f"{VAL_DATASET} holds {len(prompts)} tasks, expected {VAL_PROMPTS}")
    evaluation = runtime.load_raw()["evaluation"]
    jobs = val_jobs(sorted(prompts))
    progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/{arm.key}_val.jsonl"
    recovered = {
        (row["task_id"], int(row["sample_idx"])): row for row in volume_rows(progress_remote) if row.get("task_id")
    }
    have = {key: row for key, row in recovered.items() if g6.valid_rollout(row)}
    plan = {
        "label": arm.label,
        "model": {"kind": "volume", "path": checkpoint, "served_name": f"gemma4-26b-{arm.key}"},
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
        "done": [[task_id, index] for task_id, index in have],
    }
    report: dict[str, Any] = {}
    if len(have) < len(jobs):
        budget = option_a_assert(ledger, "val")
        ledger.assert_can_spend("G", GATE_STAGE_RESERVE_USD["val"])
        print(
            f"[val/{arm.key}] {len(jobs) - len(have)} of {len(jobs)} samples to answer from {checkpoint} "
            f"(seeds {','.join(str(seed) for seed in VAL_SEEDS)}, T={evaluation['temperature']}, "
            f"top_p={evaluation['top_p']}): ${budget['option_a_spend_usd']:.2f} of the "
            f"${OPTION_A_CAP_USD:.2f} option ceiling"
        )
        try:
            report = gpu_module().remote_call(gpu_module().eval_val_3seed, plan)
        except Exception as error:  # noqa: BLE001 - recover the rows the session already committed
            report = {
                "status": "recovered_after_error",
                "error": f"{type(error).__name__}: {str(error)[:400]}",
                "rows": [],
                "capture": {"rows": 0},
            }
            print(f"[val/{arm.key}] session failed ({report['error']}); recovering from {progress_remote}")
        record_spend(ledger, stage="G", label=plan["label"], report=report)
        for row in report.get("rows") or []:
            if g6.valid_rollout(row):
                have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
        for key, row in {
            (row["task_id"], int(row["sample_idx"])): row for row in volume_rows(progress_remote)
        }.items():
            if g6.valid_rollout(row):
                have.setdefault(key, dict(row))
    else:
        print(f"[val/{arm.key}] all {len(jobs)} samples already answered on the volume, skipping the GPU")
        report = {"status": "reused_volume_rows", "rows": [], "capture": {"rows": len(have)}}

    rows = sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"]))
    write_jsonl(arm.val_raw, rows)
    if len(rows) != len(jobs):
        raise GuardrailViolation(
            f"{arm.key} val produced {len(rows)} valid completions of {len(jobs)}; a partial set cannot be graded "
            "against the frozen 54-sample comparator"
        )
    write_jsonl(
        arm.val_grader_input,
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
    command = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset",
        str(VAL_DATASET),
        "--output-dir",
        str(arm.val_grade_dir),
        "--mock-responses",
        str(arm.val_grader_input),
        "--seeds",
        ",".join(str(seed) for seed in VAL_SEEDS),
        "--model",
        checkpoint,
        "--revision",
        arm.label,
        "--concurrency",
        "8",
        "--forge",
        str(FORGE),
        "--solc",
        str(SOLC),
    ]
    print(f"[val/{arm.key}] grading {len(rows)} recorded answers with Foundry (E1-E6, judge command)")
    completed = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if completed.returncode != 0:
        raise GuardrailViolation(f"eval_solbaxbench.py failed ({completed.returncode}): {completed.stderr[-2000:]}")
    summary = read_json(arm.val_grade_dir / "summary.json")
    stats = token_stats(rows)
    base_summary = read_json(ROOT / "eval_results" / "base" / "val_summary.json")
    summary.update(
        {
            "arm": arm.key,
            "title": arm.title,
            "arm_type": arm.arm_type,
            "round": "3b",
            "checkpoint": checkpoint,
            "token_stats": stats,
            "truncation_guardrail": {
                "truncated_answer": stats["length"],
                "samples": stats["rows"],
                "limit": TRUNCATION_LIMIT,
                "pct": stats["truncated_pct"],
                "ok": stats["length"] <= TRUNCATION_LIMIT,
            },
            "rollout": {
                "gpu_seconds": report.get("gpu_seconds"),
                "est_usd": report.get("est_usd"),
                "status": report.get("status"),
                "capture": report.get("capture"),
                "raw": relative_to_root(arm.val_raw),
                "grader_input": relative_to_root(arm.val_grader_input),
                "seeds": list(VAL_SEEDS),
            },
            "baseline": {
                "source": "eval_results/base/val_summary.json",
                "aggregate": {
                    name: (base_summary.get("aggregate") or {}).get(name)
                    for name in (
                        "compile_rate",
                        "abi_ok_rate",
                        "suite_compile_error_rate",
                        "func_pass@1",
                        "sec_pass@1",
                    )
                },
            },
        }
    )
    write_json(arm.val_summary, summary)
    aggregate = summary["aggregate"]
    invalid = int((summary.get("counts") or {}).get("invalid_episodes") or 0)
    print(
        f"[val/{arm.key}] compile {aggregate['compile_rate']['mean']:.3f}, "
        f"func_pass@1 {aggregate['func_pass@1']['mean']:.3f}, "
        f"sec_pass@1 {aggregate['sec_pass@1']['mean']:.3f} +/- {aggregate['sec_pass@1']['std']:.3f}, "
        f"truncated {stats['length']}/{stats['rows']} ({stats['truncated_pct']}%), "
        f"invalid {invalid}, mean {stats['mean_ctok']} ctok"
    )
    if invalid != 0:
        raise GuardrailViolation(f"{arm.key}: {invalid} invalid episodes; a val comparator cannot carry toolchain noise")
    if stats["length"] > TRUNCATION_LIMIT:
        raise GuardrailViolation(
            f"{arm.key}: {stats['length']}/{stats['rows']} answers hit the token cap ({stats['truncated_pct']}%), "
            f"over the {TRUNCATION_LIMIT}/{stats['rows']} (15%) EOS guardrail"
        )
    return summary


# --- Stage: comparison report -------------------------------------------------------------------


def summary_metrics(summary: Mapping[str, Any]) -> dict[str, Any]:
    """The val block one arm contributes to the comparison table, read off its own summary."""
    aggregate = summary.get("aggregate") or {}
    overall = summary.get("overall") or {}
    counts = summary.get("counts") or {}
    stats = summary.get("token_stats") or {}
    sec = aggregate.get("sec_pass@1") or {}
    func = aggregate.get("func_pass@1") or {}
    truncated_answer = stats.get("length", (overall.get("failure_counts") or {}).get("truncated_answer", 0))
    truncated_of = stats.get("rows", counts.get("samples"))
    truncated_pct = stats.get("truncated_pct")
    if truncated_pct is None and truncated_of:
        truncated_pct = round(100.0 * float(truncated_answer or 0) / float(truncated_of), 2)
    return {
        "samples": counts.get("samples"),
        "valid_episodes": counts.get("valid_episodes"),
        "invalid_episodes": counts.get("invalid_episodes"),
        "truncated_answer": truncated_answer,
        "truncated_of": truncated_of,
        "truncated_pct": truncated_pct,
        "mean_ctok": stats.get("mean_ctok"),
        "compile_rate": (aggregate.get("compile_rate") or {}).get("mean"),
        "abi_ok_rate": (aggregate.get("abi_ok_rate") or {}).get("mean"),
        "func_pass@1": func.get("mean"),
        "func_pass@1_per_seed": func.get("per_seed"),
        "sec_pass@1_mean": sec.get("mean"),
        "sec_pass@1_std": sec.get("std"),
        "sec_pass@1_per_seed": sec.get("per_seed"),
        "sec_given_func": (aggregate.get("sec_given_func") or {}).get("mean"),
        "failure_counts": overall.get("failure_counts"),
    }


def training_telemetry(guardrails_path: Path) -> dict[str, Any] | None:
    """The training block for one arm, or ``None`` for an arm that never trained (the soup, the base model)."""
    guard = read_json(guardrails_path)
    if not guard:
        return None
    checkpoint = guard.get("checkpoint") or {}
    delta = checkpoint.get("weight_delta") or {}
    deltas = {
        str(entry.get("tensor")): {
            "delta_norm": entry.get("delta_norm"),
            "relative_delta": entry.get("relative_delta"),
        }
        for entry in (delta.get("tensors") or checkpoint.get("delta_tensors") or [])
        if entry.get("tensor")
    }
    return {
        "steps_logged": guard.get("steps_logged"),
        "loss_first": guard.get("loss_first"),
        "loss_last": guard.get("loss_last"),
        "losses_finite": guard.get("losses_finite"),
        "grad_norms_finite": guard.get("grad_norms_finite"),
        "grad_norm_median": guard.get("grad_norm_median"),
        "grad_norm_max": guard.get("grad_norm_max"),
        "positive_kl_mean_max": guard.get("positive_kl_mean_max"),
        "negative_kl_mean_max": guard.get("negative_kl_mean_max"),
        "kl_within_bounds": guard.get("kl_within_bounds"),
        "mean_completion_tokens": guard.get("mean_completion_tokens"),
        "peak_gpu_mib": guard.get("peak_gpu_mib"),
        "wall_clock_seconds": guard.get("wall_clock_seconds"),
        "gpu_seconds": guard.get("gpu_seconds"),
        "est_usd": guard.get("est_usd"),
        "weights_updated": delta.get("weights_updated", checkpoint.get("weights_updated")),
        "delta_norm": deltas,
    }


COMPARISON_ARMS: tuple[dict[str, Any], ...] = (
    {
        "key": "base",
        "title": "Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498)",
        "summary": ROOT / "eval_results" / "base" / "val_summary.json",
        "guardrails": None,
        "spend_labels": (),
    },
    {
        "key": "r1_dapo_lora",
        "title": "R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05)",
        "summary": VAL_DIR / "round_1_val_summary.json",
        "guardrails": EVIDENCE_DIR / "round_1_guardrails.json",
        "spend_labels": (),
    },
    {
        "key": "r1b_lora",
        "title": "R1b-LoRA (1ep, grpo, lr 1e-5)",
        "summary": VAL_DIR / "r1b_lora_val_summary.json",
        "guardrails": EVIDENCE_DIR / "r1b_lora_guardrails.json",
        "spend_labels": ("g6-r1b-lora", "g6-r1b-lora-val-3seed"),
    },
    {
        "key": "r1b_fullft",
        "title": "R1b-FullFT (1ep, grpo, lr 2e-6)",
        "summary": VAL_DIR / "r1b_fullft_val_summary.json",
        "guardrails": EVIDENCE_DIR / "r1b_fullft_guardrails.json",
        "spend_labels": ("g6-r1b-fullft", "g6-r1b-fullft-val-3seed"),
    },
    {
        "key": "r2_fullft",
        "title": "R2-FullFT (1ep, 155 prompts, lr 2e-6)",
        "summary": VAL_DIR / "round_2_val_summary.json",
        "guardrails": EVIDENCE_DIR / "round_2_guardrails.json",
        "spend_labels": ("g6-fullft-round-2", "g6-round-2-val-3seed"),
    },
    {
        "key": "r3_fullft",
        "title": "R3-FullFT (1ep, 168 prompts, lr 1.5e-6)",
        "summary": VAL_DIR / "round_3_val_summary.json",
        "guardrails": EVIDENCE_DIR / "round_3_guardrails.json",
        "spend_labels": ("g6-fullft-round-3", "g6-round-3-val-3seed"),
    },
    {
        "key": "r3b_fullft",
        "title": "R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12)",
        "summary": VAL_DIR / "r3b_fullft_val_summary.json",
        "guardrails": EVIDENCE_DIR / "r3b_fullft_guardrails.json",
        "spend_labels": ("g6-fullft-round-3b", "g6-r3b-fullft-val-3seed"),
    },
    {
        "key": "r2_r3_soup_70_30",
        "title": "R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training)",
        "summary": VAL_DIR / "r2_r3_soup_val_summary.json",
        "guardrails": None,
        "spend_labels": ("g6-r2-r3-soup-merge", "g6-r2-r3-soup-val-3seed"),
    },
)


def arm_spend(ledger, labels: Sequence[str]) -> dict[str, Any]:
    wanted = set(labels)
    entries = [
        entry
        for entry in ledger.all_entries()
        if str(entry.get("label") or "") in wanted or str(entry.get("label") or "").split(":")[0] in wanted
    ]
    return {
        "entries": entries,
        "total_usd": round(sum(float(entry.get("est_usd") or 0.0) for entry in entries), 4),
        "gpu_seconds": round(sum(float(entry.get("gpu_seconds") or 0.0) for entry in entries), 1),
    }


def build_comparison() -> dict[str, Any]:
    """Assemble the eight-arm comparison from artifacts on disk, recomputing no graded number."""
    ledger = g6_module().BudgetLedger()
    arms: list[dict[str, Any]] = []
    for spec in COMPARISON_ARMS:
        summary = read_json(spec["summary"])
        if not summary:
            raise SystemExit(f"{relative_to_root(spec['summary'])} is missing: run --stages val first")
        arms.append(
            {
                "key": spec["key"],
                "title": spec["title"],
                "checkpoint": summary.get("checkpoint") or summary.get("model"),
                "val": summary_metrics(summary),
                "training": training_telemetry(spec["guardrails"]) if spec["guardrails"] else None,
                "spend": arm_spend(ledger, spec["spend_labels"]),
                "artifacts": {"val_summary": relative_to_root(spec["summary"])},
            }
        )
    comparison = {
        "schema_version": "solbaxbench.g6_r3b_option_a_comparison.v1",
        "generated_at_utc": utc_now(),
        "gate": {"G6": "PENDING_HUMAN_REVIEW", "G7": "LOCKED", "G8": "LOCKED"},
        "dataset": {
            "path": relative_to_root(R3B_DATASET),
            "sha256": sha256_file(R3B_DATASET) if R3B_DATASET.is_file() else None,
            "groups": R3B_GROUPS,
            "completions": R3B_COMPLETIONS,
            "source": relative_to_root(R3_DATASET),
            "source_sha256": R3_DATASET_SHA256,
            "new_rollouts": 0,
            "whitecircle_events": 0,
            "heldout_opened": False,
        },
        "settings": {
            "r3b_fullft": {
                "base_model": R2_CHECKPOINT,
                "overrides": training_overrides(),
                "dropped_keys": list(R3B_DROP_KEYS),
            },
            "r2_r3_soup_70_30": soup_plan(),
            "val": {
                "dataset": relative_to_root(VAL_DATASET),
                "tasks": VAL_PROMPTS,
                "seeds": list(VAL_SEEDS),
                "samples": VAL_SAMPLES,
                "temperature": runtime.load_raw()["evaluation"]["temperature"],
                "top_p": runtime.load_raw()["evaluation"]["top_p"],
            },
        },
        "arms": arms,
        "budget": {
            "cap_usd": ledger.cap_usd,
            "cumulative_g6_usd": ledger.total(),
            "option_a_cap_usd": OPTION_A_CAP_USD,
            "option_a_spend_usd": option_a_spend(ledger),
            "option_a_entries": option_a_entries(ledger),
            "remaining_gate_usd": round(ledger.cap_usd - ledger.total(), 4),
        },
    }
    comparison["takeaway"] = takeaway(comparison)
    write_json(EVIDENCE_DIR / "r3b_option_a_comparison.json", comparison)
    write_comparison_markdown(comparison)
    return comparison


def takeaway(comparison: Mapping[str, Any]) -> dict[str, Any]:
    """The technical reading of the table: what each new arm did against the Round 2 baseline."""
    by_key = {arm["key"]: arm for arm in comparison["arms"]}
    r2 = by_key["r2_fullft"]["val"]
    r3 = by_key["r3_fullft"]["val"]
    r3b = by_key["r3b_fullft"]["val"]
    soup = by_key["r2_r3_soup_70_30"]["val"]
    candidates = ("r2_fullft", "r3_fullft", "r3b_fullft", "r2_r3_soup_70_30")
    best = max((by_key[key]["val"]["sec_pass@1_mean"] or 0.0, key) for key in candidates)
    r3b_delta = round((r3b["sec_pass@1_mean"] or 0.0) - (r2["sec_pass@1_mean"] or 0.0), 6)
    soup_delta = round((soup["sec_pass@1_mean"] or 0.0) - (r2["sec_pass@1_mean"] or 0.0), 6)
    lines = [
        (
            "Round 3's regression reads as a step-size problem, not a data problem: re-training the same cached "
            f"rollouts at lr 6.0e-07 with kl_beta 0.12 moved val sec_pass@1 from {r3['sec_pass@1_mean']:.4f} "
            f"(R3, lr 1.5e-06) to {r3b['sec_pass@1_mean']:.4f} ({r3b_delta:+.4f} vs R2's "
            f"{r2['sec_pass@1_mean']:.4f})."
        ),
        (
            f"The 0.70/0.30 soup lands at {soup['sec_pass@1_mean']:.4f} ({soup_delta:+.4f} vs R2) with "
            f"func_pass@1 {soup['func_pass@1']:.4f} against R2's {r2['func_pass@1']:.4f}: averaging weights "
            "interpolates two checkpoints' behaviour rather than adding their strengths."
        ),
        (
            f"Argmax over the post-Round-1 arms is `{best[1]}` at {best[0]:.4f}. With 54 samples one task is "
            "1/54 = 0.0185, so a gap inside one or two samples is a tie and the selection rule's tie-breakers "
            "(func_pass@1, compile_rate, truncated_rate) decide it."
        ),
    ]
    return {
        "best_arm": best[1],
        "best_sec_pass@1": round(best[0], 6),
        "r3b_vs_r2_sec_delta": r3b_delta,
        "soup_vs_r2_sec_delta": soup_delta,
        "lines": lines,
    }


def _fmt(value: Any, digits: int = 4) -> str:
    return "n/a" if value is None else f"{float(value):.{digits}f}"


def _pct(value: Any, digits: int = 1) -> str:
    return "n/a" if value is None else f"{100.0 * float(value):.{digits}f}%"


def _num(value: Any, digits: int = 1) -> str:
    return "n/a" if value is None else f"{float(value):,.{digits}f}"


def write_comparison_markdown(comparison: Mapping[str, Any]) -> Path:
    """Render the eight-arm packet: every number here is read from the JSON written beside it."""
    arms = comparison["arms"]
    dataset = comparison["dataset"]
    budget = comparison["budget"]
    take = comparison["takeaway"]
    settings = comparison["settings"]
    lines: list[str] = []
    add = lines.append

    add("# G6 Round 3b Option A — gentle FullFT polish and a 0.70/0.30 R2/R3 weight soup")
    add("")
    add(
        f"Generated {comparison['generated_at_utc']} from the artifacts this option wrote. Both new arms come from "
        f"artifacts the gate already paid for: the cached Round 3 rollouts (`{dataset['source']}`, SHA-256 "
        f"`{dataset['source_sha256']}`) filtered to the {dataset['groups']} groups with at least two compiling "
        f"completions ({dataset['completions']} completions, `{dataset['path']}`), and the two checkpoints Rounds 2 "
        f"and 3 already trained. New rollouts: **{dataset['new_rollouts']}**. White Circle events: "
        f"**{dataset['whitecircle_events']}**. `data/heldout.jsonl` opened: **no**."
    )
    add("")
    add("| arm | what it is | checkpoint |")
    add("| --- | --- | --- |")
    add(
        "| `r3b_fullft` | warm start from R2 `checkpoint-26`, 1 epoch on the 107 filtered groups, `lr 6.0e-07`, "
        f"`kl_beta 0.12`, grpo, bce 2.0 | `{R2_CHECKPOINT}` → `{R3B_OUTPUT_DIR}` |"
    )
    add(
        "| `r2_r3_soup_70_30` | `"
        f"{settings['r2_r3_soup_70_30']['left_weight']} * {settings['r2_r3_soup_70_30']['left']} + "
        f"{settings['r2_r3_soup_70_30']['right_weight']} * {settings['r2_r3_soup_70_30']['right']}`"
        f", shard by shard in float32 on a Modal CPU container | `{SOUP_CHECKPOINT}` |"
    )
    add("")
    add(
        "Neither pinned YAML was edited: every Round 3b value travelled as a runtime override, and `model_revision` "
        "was dropped (a volume path has no Hub revision), so the G4/G5 hashes in `gates.json` still resolve."
    )
    add("")

    add("## 1. Validation scoreboard — `data/val.jsonl`, 18 tasks x seeds 0,1,2 = 54 samples")
    add("")
    add("| arm | compile_rate | func_pass@1 | **sec_pass@1** | sec \\| func | truncated | invalid | mean ctok | spend |")
    add("| --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for arm in arms:
        val = arm["val"]
        add(
            f"| {arm['title']} | {_pct(val['compile_rate'])} | {_fmt(val['func_pass@1'])} | "
            f"**{_fmt(val['sec_pass@1_mean'])} ± {_fmt(val['sec_pass@1_std'])}** | "
            f"{_pct(val['sec_given_func'])} | {val['truncated_answer']}/{val['truncated_of']} "
            f"({_num(val['truncated_pct'], 2)}%) | {val['invalid_episodes']}/{val['samples']} | "
            f"{_num(val['mean_ctok'], 0)} | ${_num(arm['spend']['total_usd'], 4)} |"
        )
    add("")
    add("`sec_pass@1` requires compile, ABI match, the functional suite and every frozen defensive property.")
    add("")

    add("### Per-seed `sec_pass@1`")
    add("")
    add("| arm | seed 0 | seed 1 | seed 2 | mean ± std |")
    add("| --- | --- | --- | --- | --- |")
    for arm in arms:
        val = arm["val"]
        per_seed = val.get("sec_pass@1_per_seed") or {}
        add(
            f"| {arm['title']} | {_fmt(per_seed.get('0'))} | {_fmt(per_seed.get('1'))} | {_fmt(per_seed.get('2'))} | "
            f"{_fmt(val['sec_pass@1_mean'])} ± {_fmt(val['sec_pass@1_std'])} |"
        )
    add("")

    add("### Per-seed `func_pass@1`")
    add("")
    add("| arm | seed 0 | seed 1 | seed 2 | mean |")
    add("| --- | --- | --- | --- | --- |")
    for arm in arms:
        val = arm["val"]
        per_seed = val.get("func_pass@1_per_seed") or {}
        add(
            f"| {arm['title']} | {_fmt(per_seed.get('0'))} | {_fmt(per_seed.get('1'))} | {_fmt(per_seed.get('2'))} | "
            f"{_fmt(val['func_pass@1'])} |"
        )
    add("")

    add("### Turn termination")
    add("")
    add("| arm | truncated_answer | truncated % | mean ctok | invalid episodes |")
    add("| --- | --- | --- | --- | --- |")
    for arm in arms:
        val = arm["val"]
        add(
            f"| {arm['title']} | {val['truncated_answer']}/{val['truncated_of']} | "
            f"{_num(val['truncated_pct'], 2)}% | {_num(val['mean_ctok'], 0)} | {val['invalid_episodes']} |"
        )
    add("")
    add("The guardrail is `truncated_answer <= 8/54` (14.8%) on every arm, and `invalid_episodes == 0`.")
    add("")

    add("## 2. Training telemetry for the arms that trained")
    add("")
    add("| metric | R2-FullFT | R3-FullFT | R3b-FullFT |")
    add("| --- | --- | --- | --- |")
    blocks = {
        arm["key"]: arm["training"] for arm in arms if arm["key"] in {"r2_fullft", "r3_fullft", "r3b_fullft"}
    }

    def three(label: str, getter) -> str:
        cells = [getter(blocks.get(key) or {}) for key in ("r2_fullft", "r3_fullft", "r3b_fullft")]
        return f"| {label} | {cells[0]} | {cells[1]} | {cells[2]} |"

    add(three("steps logged", lambda t: str(t.get("steps_logged"))))
    add(three("loss first → last", lambda t: f"{_fmt(t.get('loss_first'))} → {_fmt(t.get('loss_last'))}"))
    add(three("positive/kl_mean max", lambda t: _fmt(t.get("positive_kl_mean_max"))))
    add(three("negative/kl_mean max", lambda t: _fmt(t.get("negative_kl_mean_max"))))
    add(three("kl within 0.50", lambda t: str(t.get("kl_within_bounds"))))
    add(
        three(
            "grad_norm median / max",
            lambda t: f"{_fmt(t.get('grad_norm_median'), 2)} / {_fmt(t.get('grad_norm_max'), 2)}",
        )
    )
    add(three("mean completion tokens", lambda t: _num(t.get("mean_completion_tokens"), 0)))
    add(three("wall clock (s)", lambda t: _num(t.get("wall_clock_seconds"), 1)))
    add(three("GPU seconds", lambda t: _num(t.get("gpu_seconds"), 1)))
    add(three("Modal spend", lambda t: f"${_num(t.get('est_usd'), 4)}"))

    def delta(block: Mapping[str, Any], needle: str) -> str:
        for name, entry in (block.get("delta_norm") or {}).items():
            if needle in name:
                return _fmt(entry.get("relative_delta"), 6)
        return "n/a"

    add(three("attention relative delta (`layers.0.self_attn.q_proj`)", lambda t: delta(t, ".self_attn.")))
    add(three("expert relative delta (`layers.0.experts.down_proj`)", lambda t: delta(t, ".experts.")))
    add("")
    add(
        "All three rounds moved the same tensors, so the relative deltas are comparable: Round 3b's gentler step size "
        "is visible as a smaller displacement from the same warm start than Round 3's."
    )
    add("")

    add("## 3. Modal spend for Option A")
    add("")
    add("| item | GPU / CPU seconds | USD |")
    add("| --- | --- | --- |")
    for entry in budget["option_a_entries"]:
        add(
            f"| {entry.get('stage')} (`{entry.get('label')}`) | {_num(entry.get('gpu_seconds'), 1)} | "
            f"${_num(entry.get('est_usd'), 4)} |"
        )
    add(
        f"| **Option A total** | | **${_num(budget['option_a_spend_usd'], 4)} of "
        f"${_num(budget['option_a_cap_usd'], 2)}** |"
    )
    add(f"| **Cumulative G6** | | **${_num(budget['cumulative_g6_usd'], 4)} of ${_num(budget['cap_usd'], 2)}** |")
    add(f"| **Remaining for G6** | | **${_num(budget['remaining_gate_usd'], 4)}** |")
    add("")
    add(
        "The merge is a CPU container (`cpu=8`, `memory=65536` MiB, no GPU) recorded at stage `M`; every other entry "
        "is a Modal GPU session recorded at its own stage."
    )
    add("")

    add("## 4. Technical takeaway")
    add("")
    for line in take["lines"]:
        add(f"- {line}")
    add("")
    add(
        f"Best post-Round-1 arm on `sec_pass@1`: `{take['best_arm']}` at {take['best_sec_pass@1']:.4f}. The gate's "
        "selection rule was re-run over all eight arms; `gate_evidence/G6/selected_checkpoint.json` records the "
        "checkpoint it advanced, which is decided strictly on this table."
    )
    add("")
    add("## 5. Artifacts")
    add("")
    for arm in arms:
        add(f"- **{arm['title']}** — `{arm['artifacts']['val_summary']}`")
    add(
        "- **Filter** — `gate_evidence/G6/r3b_dataset_filter.json`; **polish guardrails** — "
        "`gate_evidence/G6/r3b_fullft_guardrails.json`; **soup receipt** — "
        "`gate_evidence/G6/r2_r3_soup_merge_receipt.json`"
    )
    add("")
    add(
        "Generated by `scripts/run_g6_r3b_option_a.py --stages report` from the artifacts above; no number here was "
        "transcribed by hand. G6 stays `PENDING_HUMAN_REVIEW`, G7-G8 stay `LOCKED`, and nothing was committed or "
        "pushed."
    )
    add("")
    path = EVIDENCE_DIR / "r3b_option_a_comparison.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


# --- CLI ----------------------------------------------------------------------------------------


def gate_state() -> dict[str, str]:
    ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
    return {gate["gate_id"]: gate["status"] for gate in ledger["gates"]}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stages",
        default="all",
        help="Comma-separated subset of dataset,train,merge,val,report, or 'all'.",
    )
    parser.add_argument("--arms", default=",".join(arm.key for arm in VAL_ARMS), help="Val arms, comma separated.")
    args = parser.parse_args(argv)

    stages = [stage.strip().lower() for stage in args.stages.split(",") if stage.strip()]
    if stages == ["all"]:
        stages = ["dataset", "train", "merge", "val", "report"]
    unknown = [stage for stage in stages if stage not in {"dataset", "train", "merge", "val", "report"}]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}")
    keys = [key.strip() for key in args.arms.split(",") if key.strip()]
    arms: list[ValArm] = []
    for key in keys:
        if key not in VAL_ARM_BY_KEY:
            raise SystemExit(f"unknown arm {key!r}; choose from {sorted(VAL_ARM_BY_KEY)}")
        arms.append(VAL_ARM_BY_KEY[key])

    state = gate_state()
    if state.get("G6") not in {"IN_PROGRESS", "PENDING_HUMAN_REVIEW"}:
        raise SystemExit(f"G6 is {state.get('G6')!r}: refuse to spend GPU on a closed gate")
    if state.get("G7") != "LOCKED" or state.get("G8") != "LOCKED":
        raise SystemExit(f"G7/G8 must stay LOCKED while G6 runs, got {state.get('G7')!r}/{state.get('G8')!r}")

    ROUNDS_DIR.mkdir(parents=True, exist_ok=True)
    VAL_DIR.mkdir(parents=True, exist_ok=True)
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    ledger = g6_module().BudgetLedger()
    print(
        f"G6 Round 3b Option A: stages {','.join(stages)}; arms {','.join(arm.key for arm in arms)}; "
        f"${option_a_spend(ledger):.2f} of ${OPTION_A_CAP_USD:.2f} option spend, "
        f"${ledger.total():.2f} of ${ledger.cap_usd:.2f} cumulative G6"
    )
    if "dataset" in stages:
        stage_dataset()
    if "train" in stages:
        stage_train()
    if "merge" in stages:
        stage_merge()
    for arm in arms:
        if "val" in stages:
            stage_val(arm)
    if "report" in stages:
        comparison = build_comparison()
        print(
            f"[report] gate_evidence/G6/r3b_option_a_comparison.md and .json written; best arm "
            f"{comparison['takeaway']['best_arm']} at {comparison['takeaway']['best_sec_pass@1']}"
        )
    print(
        f"G6 Round 3b Option A: ${option_a_spend(ledger):.4f} of ${OPTION_A_CAP_USD:.2f} option spend, "
        f"${ledger.total():.4f} of ${ledger.cap_usd:.2f} cumulative G6 "
        f"(${round(ledger.cap_usd - ledger.total(), 4):.4f} left)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
