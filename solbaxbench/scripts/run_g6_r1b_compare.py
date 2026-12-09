"""G6 Round 1b: the same cached Round 1 dataset trained by both arms, then compared on `data/val.jsonl`.

    PYTHONPATH=. .venv/bin/python scripts/run_g6_r1b_compare.py --stages all

Round 1 trained one arm (LoRA, `dapo`, 2 epochs, lr 2e-5, kl_beta 0.05) and its validation rollouts hit an
end-of-turn bug: 32 of 54 answers ran to the 6144-token cap instead of closing the turn. Round 1b re-trains the
*exact cached* Round 1 dataset -- 74 Goldilocks groups, 648 completions, all 1,304 White Circle verdicts already
journalled -- with the reviewed corrections applied identically to two arms:

    A  R1b-LoRA     configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml   lr 1.0e-05
    B  R1b-FullFT   configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml        lr 2.0e-06

and both at `loss_type: grpo`, `best_completion_emphasis: 2.0`, 1 epoch, gradient accumulation 8 (32 completions
per optimizer step), warmup 2, `kl_beta: 0.08`, test_size 0.05, seed 0. Four stages, no new rollouts and no API:

    dataset  hash the local JSONL against the frozen digest and prove the volume holds the same bytes
    train    two Modal H200:4 runs, one per arm, from the same staged file into separate checkpoint dirs
    val      18 `data/val.jsonl` prompts x seeds 0,1,2 per arm (Modal 1x H200, vLLM), graded by local Foundry
    report   the 4-way scoreboard (base / R1-DAPO LoRA / R1b-LoRA / R1b-FullFT) as JSON and Markdown

Nothing here samples `data/train.jsonl` (the dataset is already built), calls White Circle, or opens
`data/heldout.jsonl`: the training reward is frozen on disk, so re-running the comparison cannot move it, and the
held-out split stays reserved for G7. Both pinned YAML files are read, never written; every Round 1b value arrives as
a runtime override, so the G4/G5 hashes in `gates.json` keep resolving.

Resumability is per arm and per artifact. A `train_run.json` whose run succeeded makes the training stage a no-op for
that arm; a written `<arm>_val_summary.json` makes its validation a no-op; and a validation session that died before
returning resumes from the progress file it was appending to on the volume. A training stage whose checkpoint exists
on the volume with no local report is refused rather than silently re-billed (`--adopt-existing` records it as
unverified instead).

Budget: cumulative G6 Modal spend is read from `eval_results/g6_rounds/budget.json`, this comparison's own entries
live beside it in `eval_results/g6_rounds/r1b_budget.json`, and a paid stage never launches when the comparison would
cross its `$15.00` ceiling.
"""

from __future__ import annotations

import argparse
from collections import Counter
from dataclasses import dataclass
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
DATASET_LOCAL = ROOT / "data" / "offline_grpo_round_1.jsonl"
DATASET_REMOTE = "/mnt/halo/solbaxbench/data/offline_grpo_round_1.jsonl"
DATASET_SHA256 = "20c0a30b3d6e078c5fb2a98d26159c0b9c5863b8e0490d2fb130452d83e5a8ba"
DATASET_GROUPS = 74
DATASET_COMPLETIONS = 648
VAL_DATASET = ROOT / "data" / "val.jsonl"
ROUNDS_DIR = ROOT / "eval_results" / "g6_rounds"
VAL_DIR = ROOT / "eval_results" / "g6_val"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G6"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
LORA_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"
FULLFT_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"

VAL_PROMPTS = 18
VAL_SEEDS = (0, 1, 2)
VAL_SAMPLES = VAL_PROMPTS * len(VAL_SEEDS)
TRUNCATION_LIMIT = 8  # 8/54 = 14.8%; 9/54 = 16.7% would cross the 15% guardrail
KL_MEAN_MAX = 0.50
MIN_MEAN_COMPLETION_TOKENS = 200

# The approved comparison ceiling: Round 1 spent $6.06 of the gate's $25.00 and this comparison may take the
# cumulative G6 figure to $15.00 at most, leaving the rest for Rounds 2 and 3 on the winning arm.
COMPARE_CUMULATIVE_CAP_USD = 15.0
GATE_CAP_USD = 25.0
STAGE_RESERVE_USD = {"train": 4.0, "val": 1.5}
# Inside the 1000 s Modal cap ``scripts/modal_g6_runner.train_round`` now enforces: a trainer deadline beyond the
# container's own timeout would be killed by the container instead of stopping itself and writing its log.
TRAIN_WALL_CLOCK_SECONDS = 860
TRAIN_NPROC = 4
VAL_CONCURRENCY = 24
VAL_MAX_MODEL_LEN = 12288
VAL_MAX_NUM_SEQS = 64

# Every Round 1b value that differs from the pinned files, applied identically to both arms except the learning rate.
SHARED_TRAIN_OVERRIDES: dict[str, Any] = {
    "loss_type": "grpo",
    "best_completion_emphasis": 2.0,
    "num_train_epochs": 1.0,
    "gradient_accumulation_steps": 8,
    "warmup_steps": 2,
    "kl_beta": 0.08,
    "test_size": 0.05,
    "seed": 0,
    "save_strategy": "epoch",
    "save_steps": 500,
    "save_total_limit": 1,
    "logging_steps": 1,
}


class GuardrailViolation(RuntimeError):
    """A Round 1b abort condition: the comparison stops and the failure is recorded rather than smoothed over."""


@dataclass(frozen=True)
class Arm:
    """One training arm: which pinned file, which learning rate, and where its artifacts land."""

    key: str
    label: str
    title: str
    pinned_config: Path
    config_in_image: str
    learning_rate: float
    output_dir_remote: str
    expects_adapter: bool

    @property
    def round_dir(self) -> Path:
        return ROUNDS_DIR / self.key

    @property
    def train_run(self) -> Path:
        return self.round_dir / "train_run.json"

    @property
    def train_plan(self) -> Path:
        return self.round_dir / "train_plan.json"

    @property
    def val_run(self) -> Path:
        return self.round_dir / "val_run.json"

    @property
    def metrics(self) -> Path:
        return EVIDENCE_DIR / f"{self.key}_metrics.jsonl"

    @property
    def guardrails(self) -> Path:
        return EVIDENCE_DIR / f"{self.key}_guardrails.json"

    @property
    def token_stats_path(self) -> Path:
        return EVIDENCE_DIR / f"{self.key}_val_token_stats.json"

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


ARMS: tuple[Arm, ...] = (
    Arm(
        key="r1b_lora",
        label="g6-r1b-lora",
        title="R1b-LoRA",
        pinned_config=LORA_CONFIG,
        config_in_image="/opt/solbaxbench/offline-grpo-nothink-lora.yaml",
        learning_rate=1.0e-05,
        output_dir_remote="/mnt/halo/checkpoints/g6-r1b-lora",
        expects_adapter=True,
    ),
    Arm(
        key="r1b_fullft",
        label="g6-r1b-fullft",
        title="R1b-FullFT",
        pinned_config=FULLFT_CONFIG,
        config_in_image="/opt/solbaxbench/offline-grpo-nothink.yaml",
        learning_rate=2.0e-06,
        output_dir_remote="/mnt/halo/checkpoints/g6-r1b-fullft",
        expects_adapter=False,
    ),
)
ARM_BY_KEY = {arm.key: arm for arm in ARMS}


# --- Small file helpers -------------------------------------------------------------------------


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


def gpu_module():
    """The Modal runner, imported only when a stage needs the volume or a GPU."""
    from scripts import modal_g6_runner

    return modal_g6_runner


def g6_module():
    from scripts import run_g6_round

    return run_g6_round


# --- Volume access (host side, no container) -----------------------------------------------------


def _missing(error: Exception) -> bool:
    return type(error).__name__ in {"NotFoundError", "FileNotFoundError", "IsADirectoryError"}


def volume_bytes(path: str) -> bytes | None:
    """Read one volume file from the host, or ``None`` when it is not there."""
    try:
        return b"".join(gpu_module().volume.read_file(path))
    except Exception as error:  # noqa: BLE001 - a missing entry is the answer, not a crash
        if _missing(error):
            return None
        raise


def volume_entries(path: str) -> list[Any]:
    try:
        return list(gpu_module().volume.listdir(path, recursive=False))
    except Exception as error:  # noqa: BLE001 - an absent directory holds nothing
        if _missing(error):
            return []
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


# --- Budget ledger ------------------------------------------------------------------------------


class ComparisonLedger:
    """This comparison's Modal spend, plus the Round 1 entries it inherits from.

    Two files, on purpose: ``eval_results/g6_rounds/budget.json`` is Round 1's record and is never rewritten here,
    while ``r1b_budget.json`` holds this comparison's entries. The ceiling is cumulative so one arm cannot quietly
    consume the budget the other arm and Rounds 2-3 need.
    """

    def __init__(self, path: Path = ROUNDS_DIR / "r1b_budget.json") -> None:
        self.path = path

    def entries(self) -> list[dict[str, Any]]:
        return list(read_json(self.path).get("entries") or [])

    def prior_entries(self) -> list[dict[str, Any]]:
        return list(read_json(ROUNDS_DIR / "budget.json").get("entries") or [])

    def total(self) -> float:
        return round(sum(float(entry.get("est_usd") or 0.0) for entry in self.entries()), 4)

    def prior_total(self) -> float:
        return round(sum(float(entry.get("est_usd") or 0.0) for entry in self.prior_entries()), 4)

    def cumulative(self) -> float:
        return round(self.prior_total() + self.total(), 4)

    def record(self, *, arm: str, stage: str, label: str, est_usd: float, gpu_seconds: float | None) -> dict[str, Any]:
        entries = self.entries()
        entry = {
            "arm": arm,
            "stage": stage,
            "label": label,
            "est_usd": round(float(est_usd or 0.0), 4),
            "gpu_seconds": round(float(gpu_seconds or 0.0), 1),
            "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        entries.append(entry)
        write_json(
            self.path,
            {
                "schema_version": "solbaxbench.g6_r1b_budget.v1",
                "cumulative_cap_usd": COMPARE_CUMULATIVE_CAP_USD,
                "gate_cap_usd": GATE_CAP_USD,
                "prior_g6_usd": self.prior_total(),
                "entries": entries,
            },
        )
        return entry

    def assert_can_spend(self, arm: str, stage: str, reserve_usd: float) -> dict[str, float]:
        cumulative = self.cumulative()
        if cumulative + reserve_usd > COMPARE_CUMULATIVE_CAP_USD:
            raise GuardrailViolation(
                f"{arm} {stage}: ${cumulative:.2f} of G6 Modal spend already recorded + ${reserve_usd:.2f} "
                f"reserved would cross the ${COMPARE_CUMULATIVE_CAP_USD:.2f} comparison ceiling; refusing to launch"
            )
        return {"cumulative_usd": cumulative, "reserve_usd": reserve_usd, "ceiling_usd": COMPARE_CUMULATIVE_CAP_USD}


# --- Stage: dataset -----------------------------------------------------------------------------


def stage_dataset() -> dict[str, Any]:
    """Prove the local JSONL and the volume copy are the frozen Round 1 dataset before any GPU is booked."""
    if not DATASET_LOCAL.is_file():
        raise SystemExit(f"{DATASET_LOCAL} does not exist")
    g6_module().assert_not_heldout(DATASET_LOCAL)
    local_sha = sha256_file(DATASET_LOCAL)
    if local_sha != DATASET_SHA256:
        raise SystemExit(
            f"{DATASET_LOCAL} hashes to {local_sha}, the approved Round 1 dataset is {DATASET_SHA256}: "
            "refusing to train on a different file"
        )
    rows = load_jsonl(DATASET_LOCAL)
    completions = sum(len(row.get("completions") or []) for row in rows)
    if len(rows) != DATASET_GROUPS or completions != DATASET_COMPLETIONS:
        raise SystemExit(
            f"{DATASET_LOCAL} holds {len(rows)} groups / {completions} completions, "
            f"expected {DATASET_GROUPS} / {DATASET_COMPLETIONS}"
        )

    remote_payload = volume_bytes(DATASET_REMOTE)
    uploaded: dict[str, Any] | None = None
    if remote_payload is None:
        print(f"[dataset] {DATASET_REMOTE} is not on the volume: staging the frozen file")
        uploaded = gpu_module().upload_file(DATASET_LOCAL, DATASET_REMOTE)
        remote_payload = volume_bytes(DATASET_REMOTE) or b""
    remote_sha = sha256_bytes(remote_payload) if remote_payload else None
    if remote_sha != DATASET_SHA256:
        raise GuardrailViolation(
            f"{DATASET_REMOTE} hashes to {remote_sha} on Modal Volume halo-runs, the approved dataset is "
            f"{DATASET_SHA256}: a stale round would train on the wrong groups"
        )
    report = {
        "stage": "dataset",
        "local": relative_to_root(DATASET_LOCAL),
        "local_sha256": local_sha,
        "approved_sha256": DATASET_SHA256,
        "remote": DATASET_REMOTE,
        "remote_sha256": remote_sha,
        "remote_bytes": len(remote_payload),
        "groups": len(rows),
        "completions": completions,
        "goldilocks_groups": len(rows),
        "whitecircle_verdicts_reused": 1304,
        "rollouts_generated": 0,
        "whitecircle_events_this_stage": 0,
        "train_split_sampled": False,
        "heldout_opened": False,
        "staged_by_this_stage": uploaded,
        "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    write_json(EVIDENCE_DIR / "r1b_dataset_check.json", report)
    print(
        f"[dataset] {len(rows)} groups / {completions} completions; local and volume both hash to {local_sha[:12]}..."
    )
    return report


# --- Stage: training ----------------------------------------------------------------------------


def training_overrides(arm: Arm) -> dict[str, Any]:
    overrides = dict(SHARED_TRAIN_OVERRIDES)
    overrides.update(
        {
            "learning_rate": arm.learning_rate,
            "dataset": [DATASET_REMOTE],
            "output_dir": arm.output_dir_remote,
        }
    )
    return overrides


def train_mean_completion_tokens() -> tuple[float | None, str]:
    """The dataset's mean completion length, read off the Round 1 rollouts that produced it.

    Both arms train on the same cached file, so the completion lengths are the same 1,304 rollouts Round 1 recorded;
    reading their token ids is exact, where re-tokenising the rendered rows would be an estimate.
    """
    combined = ROUNDS_DIR / "round_1" / "rollout_combined.jsonl"
    if combined.is_file():
        groups = load_jsonl(combined)
        lengths = [
            len(completion.get("token_ids") or [])
            for group in groups
            for completion in group.get("completions") or []
            if completion.get("token_ids")
        ]
        if lengths:
            return statistics.fmean(lengths), relative_to_root(combined)
    summary = read_json(EVIDENCE_DIR / "round_1_summary.json")
    recorded = ((summary.get("rollouts") or {}).get("mean_completion_tokens"))
    if recorded is not None:
        return float(recorded), relative_to_root(EVIDENCE_DIR / "round_1_summary.json")
    return None, "unavailable"


def step_seconds(metrics: Sequence[Mapping[str, Any]]) -> dict[str, float | None]:
    """Per-step wall time from the trainer's cumulative ``seconds`` column, skipping the model-load gap."""
    stamps = [float(row["seconds"]) for row in metrics if row.get("seconds") is not None]
    gaps = [round(later - earlier, 2) for earlier, later in zip(stamps, stamps[1:])]
    # The first gap is the first step minus the process start: it holds the shard load, not a step.
    steps = gaps[1:] if len(gaps) > 1 else gaps
    return {
        "count": len(steps),
        "median": round(statistics.median(steps), 2) if steps else None,
        "max": round(max(steps), 2) if steps else None,
    }


def checkpoint_guardrails(arm: Arm, checkpoint: Mapping[str, Any]) -> dict[str, Any]:
    """The checkpoint claims this comparison depends on: gathered weights, and deltas that actually moved."""
    delta = checkpoint.get("weight_delta") or {}
    tensors = delta.get("tensors") or []
    per_tensor = [
        {
            "tensor": entry.get("tensor"),
            "delta_norm": entry.get("delta_norm"),
            "relative_delta": entry.get("relative_delta"),
            "changed": entry.get("changed"),
        }
        for entry in tensors
    ]
    attention = [entry for entry in per_tensor if entry["tensor"] and ".self_attn." in entry["tensor"]]
    experts = [entry for entry in per_tensor if entry["tensor"] and ".experts." in entry["tensor"]]
    adapter = checkpoint.get("adapter") or {}
    merged = bool(checkpoint.get("gathered_hf_checkpoint"))
    report = {
        "latest": checkpoint.get("latest_path") or checkpoint.get("latest"),
        "gathered_hf_checkpoint": merged,
        "checkpoints_saved": checkpoint.get("checkpoints"),
        "weight_delta_compared": delta.get("compared"),
        "weights_updated": delta.get("weights_updated"),
        "attention_changed": delta.get("attention_changed"),
        "expert_changed": delta.get("expert_changed"),
        "delta_tensors": per_tensor,
        "attention_delta_positive": bool(attention) and all((entry["delta_norm"] or 0) > 0 for entry in attention),
        "expert_delta_positive": bool(experts) and all((entry["delta_norm"] or 0) > 0 for entry in experts),
        "adapter": {
            "peft_type": adapter.get("peft_type"),
            "tensors": adapter.get("tensors"),
            "trainable_parameters": adapter.get("trainable_parameters"),
            "trainable_fraction": adapter.get("trainable_fraction"),
            "trainable_by_half": adapter.get("trainable_by_half"),
        },
    }
    report["ok"] = bool(merged and report["attention_delta_positive"] and report["expert_delta_positive"])
    if arm.expects_adapter:
        report["ok"] = bool(report["ok"] and (report["adapter"]["trainable_parameters"] or 0) > 0)
    return report


def render_and_audit(arm: Arm, overrides: Mapping[str, Any]) -> tuple[str, dict[str, Any], dict[str, Any]]:
    """Render the runtime YAML from the pinned file and audit every key against Halo's own schema."""
    text, rendered = gpu_module().render_runtime_config(
        arm.pinned_config.read_text(encoding="utf-8"), overrides, source_name=arm.pinned_config.name
    )
    import tempfile

    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / f"{arm.key}_runtime.yaml"
        path.write_text(text, encoding="utf-8")
        audit = schema.audit_config_file(path)
    unknown = audit.get("unknown_keys") or []
    if unknown:
        raise GuardrailViolation(
            f"{arm.key}: the rendered config carries keys Halo does not declare: {unknown}"
        )
    return text, rendered, audit


def stage_train(arm: Arm, *, ledger: ComparisonLedger, adopt_existing: bool = False) -> dict[str, Any]:
    """Train one arm on Modal ``H200:4`` from the frozen dataset, then read the abort rules off its metrics."""
    previous = read_json(arm.train_run)
    if previous.get("status") == "succeeded" and (previous.get("run") or {}).get("exit_code") == 0:
        print(f"[train/{arm.key}] {relative_to_root(arm.train_run)} records a finished run, skipping")
        return previous

    existing = sorted(
        entry.path
        for entry in volume_entries(arm.output_dir_remote)
        if str(entry.path).split("/")[-1].startswith("checkpoint-")
    )
    if existing and adopt_existing:
        # Adopting is the honest escape hatch for a session that saved a checkpoint and died before returning: it
        # records the path as unverified rather than re-training over it (which would wipe it and pay twice).
        latest = existing[-1]
        adopted = {
            "status": "adopted_existing_checkpoint",
            "label": arm.label,
            "adopted": True,
            "reason": "a checkpoint was on the volume with no local report; recorded unverified, no GPU was spent",
            "checkpoint": {
                "latest_path": f"{arm.output_dir_remote}/{latest}",
                "latest": latest,
                "checkpoints": [str(path).split("/")[-1] for path in existing],
                "gathered_hf_checkpoint": None,
                "weight_delta": None,
                "adapter": None,
            },
            "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        write_json(arm.train_run, adopted)
        print(f"[train/{arm.key}] adopted {latest} from the volume as unverified; no training was launched")
        return adopted
    if existing:
        raise GuardrailViolation(
            f"{arm.key}: {arm.output_dir_remote} already holds {existing} but {relative_to_root(arm.train_run)} "
            "is missing or failed. Re-training would wipe the directory and pay twice; pass --adopt-existing to "
            "record the existing checkpoint as unverified and evaluate it"
        )

    overrides = training_overrides(arm)
    text, rendered, audit = render_and_audit(arm, overrides)
    plan = {
        "label": arm.label,
        "round": 0,
        "mode": runtime.resolve_mode().name,
        "model": {
            "kind": "hub",
            "path": runtime.load_raw()["model"]["model_name_or_path"],
            "revision": runtime.load_raw()["model"]["model_revision"],
            "served_name": f"gemma4-26b-{arm.key}",
        },
        "dataset_remote": DATASET_REMOTE,
        "dataset_sha256": DATASET_SHA256,
        "output_dir_remote": arm.output_dir_remote,
        "runtime_config_path": f"/mnt/halo/solbaxbench/configs/{arm.label}_runtime.yaml",
        "runtime_config_text": text,
        "runtime_config_overrides": overrides,
        "config_pinned": {
            "path": relative_to_root(arm.pinned_config),
            "sha256": sha256_file(arm.pinned_config),
            "in_image": arm.config_in_image,
        },
        "base_snapshot": (
            f"/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/"
            f"{runtime.load_raw()['model']['model_revision']}"
        ),
        "log_remote": f"/mnt/halo/logs/{arm.label}.log",
        "nproc": TRAIN_NPROC,
        "wall_clock_seconds": TRAIN_WALL_CLOCK_SECONDS,
        "fresh": True,
    }
    write_json(
        arm.train_plan,
        {
            "schema_version": "solbaxbench.g6_r1b_train_plan.v1",
            "arm": arm.key,
            "plan": {**plan, "runtime_config_text": None},
            "runtime_config_sha256": sha256_bytes(text.encode("utf-8")),
            "runtime_config_effective": rendered["effective"],
            "config_audit": audit,
        },
    )

    ledger.assert_can_spend(arm.key, "train", STAGE_RESERVE_USD["train"])
    print(
        f"[train/{arm.key}] {arm.label} on H200:{TRAIN_NPROC} from {plan['model']['path']} "
        f"(lr {arm.learning_rate}, 1 epoch, grpo, bce 2.0, kl 0.08): ${ledger.cumulative():.2f} spent so far"
    )
    report = gpu_module().remote_call(gpu_module().train_round, plan)
    report["staged_dataset"] = {
        "remote": DATASET_REMOTE,
        "sha256": DATASET_SHA256,
        "rows": DATASET_GROUPS,
        "completions": DATASET_COMPLETIONS,
        "staged_this_invocation": False,
    }
    report["train_overrides"] = overrides
    report["config_audit"] = audit
    write_json(arm.train_run, report)
    if report.get("est_usd") is not None:
        ledger.record(
            arm=arm.key,
            stage="train",
            label=arm.label,
            est_usd=float(report["est_usd"]),
            gpu_seconds=report.get("gpu_seconds"),
        )
    if report.get("status") != "succeeded":
        raise GuardrailViolation(
            f"{arm.key} training did not succeed: {report.get('status')} / "
            f"{report.get('reason') or (report.get('log_tail') or '')[-1200:]}"
        )

    metrics = list((report.get("run") or {}).get("metrics") or [])
    write_jsonl(arm.metrics, metrics)
    mean_tokens, mean_tokens_source = train_mean_completion_tokens()
    guard = g6_module().check_train_guardrails(
        metrics, mean_completion_tokens=mean_tokens, min_completion_tokens=MIN_MEAN_COMPLETION_TOKENS
    )
    checkpoint = checkpoint_guardrails(arm, report.get("checkpoint") or {})
    guard.update(
        {
            "arm": arm.key,
            "title": arm.title,
            "label": arm.label,
            "round": "1b",
            "exit_code": (report.get("run") or {}).get("exit_code"),
            "timed_out": (report.get("run") or {}).get("timed_out"),
            "wall_clock_seconds": (report.get("run") or {}).get("wall_clock_seconds"),
            "peak_gpu_mib": ((report.get("run") or {}).get("memory") or {}).get("peak_mib"),
            "peak_gpu_fraction": ((report.get("run") or {}).get("memory") or {}).get("peak_fraction"),
            "step_seconds": step_seconds(metrics),
            "mean_completion_tokens_source": mean_tokens_source,
            "checkpoint": checkpoint,
            "est_usd": report.get("est_usd"),
            "gpu_seconds": report.get("gpu_seconds"),
            "dataset_sha256": DATASET_SHA256,
            "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
    )
    guard["ok"] = bool(guard.get("ok") and checkpoint["ok"])
    guard["delta_ok"] = bool(checkpoint["ok"])
    write_json(arm.guardrails, guard)
    print(
        f"[train/{arm.key}] {guard['steps_logged']} steps, loss {guard['loss_first']} -> {guard['loss_last']}, "
        f"positive/kl max {guard['positive_kl_mean_max']}, negative/kl max {guard['negative_kl_mean_max']}, "
        f"grad_norm {guard['grad_norm_median']}/{guard['grad_norm_max']}, {report.get('gpu_seconds')}s "
        f"(~${report.get('est_usd')})"
    )
    print(
        f"  checkpoint {checkpoint['latest']} gathered={checkpoint['gathered_hf_checkpoint']} "
        f"deltas attention={checkpoint['attention_changed']} expert={checkpoint['expert_changed']} "
        f"adapter={checkpoint['adapter']['trainable_parameters']}"
    )
    if not guard["ok"]:
        raise GuardrailViolation(
            f"{arm.key}: guardrails failed (kl_within_bounds={guard.get('kl_within_bounds')}, "
            f"completion_length_ok={guard.get('completion_length_ok')}, delta_ok={checkpoint['ok']})"
        )
    return report


# --- Stage: 3-seed validation -------------------------------------------------------------------


def token_stats(rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """Completion length and turn-termination health for one arm's 54 validation answers."""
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


def val_jobs(task_ids: Sequence[str]) -> list[dict[str, Any]]:
    return [{"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)} for seed in VAL_SEEDS for task_id in task_ids]


def stage_val(arm: Arm, *, ledger: ComparisonLedger) -> dict[str, Any]:
    """Serve one arm's checkpoint on ``data/val.jsonl`` at seeds 0,1,2 and grade every answer with Foundry."""
    if arm.val_summary.is_file():
        print(f"[val/{arm.key}] {relative_to_root(arm.val_summary)} already written, skipping")
        return read_json(arm.val_summary)

    g6 = g6_module()
    train = read_json(arm.train_run)
    checkpoint = (train.get("checkpoint") or {}).get("latest_path") or (train.get("checkpoint") or {}).get("latest")
    if not checkpoint:
        raise SystemExit(f"{relative_to_root(arm.train_run)} records no merged checkpoint to evaluate")
    val_rows = g6.load_split(VAL_DATASET)
    prompts = g6.prompts_of(val_rows)
    if len(prompts) != VAL_PROMPTS:  # pragma: no cover - the frozen split ships 18 rows
        raise SystemExit(f"{VAL_DATASET} holds {len(prompts)} tasks, expected {VAL_PROMPTS}")
    evaluation = runtime.load_raw()["evaluation"]
    jobs = val_jobs(sorted(prompts))
    progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/{arm.key}_val.jsonl"
    recovered = {(row["task_id"], int(row["sample_idx"])): row for row in volume_rows(progress_remote) if row.get("task_id")}
    have = {key: row for key, row in recovered.items() if g6.valid_rollout(row)}
    plan = {
        "label": f"{arm.label}-val-3seed",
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
        ledger.assert_can_spend(arm.key, "val", STAGE_RESERVE_USD["val"])
        print(
            f"[val/{arm.key}] {len(jobs) - len(have)} of {len(jobs)} samples to answer from {checkpoint} "
            f"(seeds {','.join(str(seed) for seed in VAL_SEEDS)}, T={evaluation['temperature']}, "
            f"top_p={evaluation['top_p']}): ${ledger.cumulative():.2f} spent so far"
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
        if report.get("est_usd") is not None:
            ledger.record(
                arm=arm.key,
                stage="val",
                label=plan["label"],
                est_usd=float(report["est_usd"]),
                gpu_seconds=report.get("gpu_seconds"),
            )
        for row in report.get("rows") or []:
            if g6.valid_rollout(row):
                have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
        for key, row in {(row["task_id"], int(row["sample_idx"])): row for row in volume_rows(progress_remote)}.items():
            if g6.valid_rollout(row):
                have.setdefault(key, dict(row))
        rows = sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"]))
        write_jsonl(arm.val_raw, rows)
    else:
        print(f"[val/{arm.key}] all {len(jobs)} samples already answered on the volume, skipping the GPU")
        report = {"status": "reused_volume_rows", "rows": [], "capture": {"rows": len(have)}}

    rows = sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"]))
    if len(rows) != len(jobs):
        raise GuardrailViolation(
            f"{arm.key} val produced {len(rows)} valid completions of {len(jobs)}; a partial set cannot be graded "
            f"against the frozen 54-sample comparator"
        )
    write_jsonl(arm.val_raw, rows)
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
        "--dataset", str(VAL_DATASET),
        "--output-dir", str(arm.val_grade_dir),
        "--mock-responses", str(arm.val_grader_input),
        "--seeds", ",".join(str(seed) for seed in VAL_SEEDS),
        "--model", checkpoint,
        "--revision", arm.label,
        "--concurrency", "8",
        "--forge", str(FORGE),
        "--solc", str(SOLC),
    ]
    print(f"[val/{arm.key}] grading {len(rows)} recorded answers with Foundry (E1-E6, judge command)")
    completed = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if completed.returncode != 0:
        raise GuardrailViolation(
            f"eval_solbaxbench.py failed ({completed.returncode}): {completed.stderr[-2000:]}"
        )
    summary = read_json(arm.val_grade_dir / "summary.json")
    stats = token_stats(rows)
    base_summary = read_json(ROOT / "eval_results" / "base" / "val_summary.json")
    base_block = {
        "source": "eval_results/base/val_summary.json",
        "aggregate": {
            name: (base_summary.get("aggregate") or {}).get(name)
            for name in ("compile_rate", "abi_ok_rate", "suite_compile_error_rate", "func_pass@1", "sec_pass@1")
        },
    }
    write_json(
        arm.token_stats_path,
        {
            "arm": arm.key,
            "title": arm.title,
            "checkpoint": checkpoint,
            "seeds": list(VAL_SEEDS),
            "sampling": summary.get("sampling"),
            "token_stats": stats,
            "truncation_guardrail": {
                "truncated_answer": stats["length"],
                "samples": stats["rows"],
                "limit": TRUNCATION_LIMIT,
                "pct": stats["truncated_pct"],
                "limit_pct": 15.0,
                "ok": stats["length"] <= TRUNCATION_LIMIT,
            },
            "failure_counts": (summary.get("overall") or {}).get("failure_counts"),
            "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        },
    )
    summary.update(
        {
            "arm": arm.key,
            "title": arm.title,
            "round": "1b",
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
            "baseline": base_block,
        }
    )
    write_json(arm.val_summary, summary)
    write_json(arm.val_run, {key: value for key, value in report.items() if key != "rows"})
    aggregate = summary["aggregate"]
    print(
        f"[val/{arm.key}] compile {aggregate['compile_rate']['mean']:.3f}, "
        f"func_pass@1 {aggregate['func_pass@1']['mean']:.3f}, "
        f"sec_pass@1 {aggregate['sec_pass@1']['mean']:.3f} +/- {aggregate['sec_pass@1']['std']:.3f}, "
        f"truncated {stats['length']}/{stats['rows']} ({stats['truncated_pct']}%), "
        f"mean {stats['mean_ctok']} ctok"
    )
    if stats["length"] > TRUNCATION_LIMIT:
        raise GuardrailViolation(
            f"{arm.key}: {stats['length']}/{stats['rows']} answers hit the token cap ({stats['truncated_pct']}%), "
            f"over the {TRUNCATION_LIMIT}/{stats['rows']} (15%) EOS guardrail"
        )
    return summary


# --- Stage: report ------------------------------------------------------------------------------


def summary_metrics(summary: Mapping[str, Any], rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """The val block one arm contributes to the scoreboard, read from its own summary and raw rows."""
    aggregate = summary.get("aggregate") or {}
    overall = summary.get("overall") or {}
    counts = summary.get("counts") or {}
    stats = summary.get("token_stats") or token_stats(rows)
    sec = aggregate.get("sec_pass@1") or {}
    return {
        "samples": counts.get("samples"),
        "valid_episodes": counts.get("valid_episodes"),
        "invalid_episodes": counts.get("invalid_episodes"),
        "truncated_answer": stats.get("length"),
        "truncated_of": stats.get("rows"),
        "truncated_pct": stats.get("truncated_pct"),
        "mean_ctok": stats.get("mean_ctok"),
        "median_ctok": stats.get("median_ctok"),
        "max_ctok": stats.get("max_ctok"),
        "stop": stats.get("stop"),
        "length_stop": stats.get("length"),
        "multi_close_code_rows": stats.get("multi_close_code_rows"),
        "compile_rate": (aggregate.get("compile_rate") or {}).get("mean"),
        "abi_ok_rate": (aggregate.get("abi_ok_rate") or {}).get("mean"),
        "suite_compile_error_rate": (aggregate.get("suite_compile_error_rate") or {}).get("mean"),
        "suite_compile_error_count": overall.get("suite_compile_error_count"),
        "func_pass@1": (aggregate.get("func_pass@1") or {}).get("mean"),
        "func_pass@1_per_seed": (aggregate.get("func_pass@1") or {}).get("per_seed"),
        "sec_pass@1_mean": sec.get("mean"),
        "sec_pass@1_std": sec.get("std"),
        "sec_pass@1_per_seed": sec.get("per_seed"),
        "sec_given_func": (aggregate.get("sec_given_func") or {}).get("mean"),
        "failure_counts": overall.get("failure_counts"),
    }


def delta_entries(checkpoint: Mapping[str, Any]) -> list[dict[str, Any]]:
    """The moved-tensor list, from either the comparison's own block or Round 1's guardrail shape."""
    if checkpoint.get("delta_tensors"):
        return list(checkpoint["delta_tensors"])
    return [
        {
            "tensor": entry.get("tensor"),
            "delta_norm": entry.get("delta_norm"),
            "relative_delta": entry.get("relative_delta"),
            "changed": entry.get("changed"),
        }
        for entry in (checkpoint.get("weight_delta") or {}).get("tensors") or []
    ]


def training_block(guardrails: Mapping[str, Any], train_run: Mapping[str, Any]) -> dict[str, Any]:
    checkpoint = guardrails.get("checkpoint") or {}
    deltas = delta_entries(checkpoint)
    return {
        "steps_logged": guardrails.get("steps_logged"),
        "loss_first": guardrails.get("loss_first"),
        "loss_last": guardrails.get("loss_last"),
        "losses_finite": guardrails.get("losses_finite"),
        "grad_norms_finite": guardrails.get("grad_norms_finite"),
        "grad_norm_median": guardrails.get("grad_norm_median"),
        "grad_norm_max": guardrails.get("grad_norm_max"),
        "positive_kl_mean_max": guardrails.get("positive_kl_mean_max"),
        "negative_kl_mean_max": guardrails.get("negative_kl_mean_max"),
        "kl_within_bounds": guardrails.get("kl_within_bounds"),
        "mean_completion_tokens": guardrails.get("mean_completion_tokens"),
        "peak_gpu_mib": guardrails.get("peak_gpu_mib"),
        "peak_gpu_fraction": guardrails.get("peak_gpu_fraction"),
        "step_seconds": guardrails.get("step_seconds"),
        "wall_clock_seconds": guardrails.get("wall_clock_seconds"),
        "gpu_seconds": guardrails.get("gpu_seconds"),
        "est_usd": guardrails.get("est_usd"),
        "overrides": (train_run.get("train_overrides") or {}),
        "checkpoint": checkpoint,
        "delta_norm": {
            entry["tensor"]: {"delta_norm": entry.get("delta_norm"), "relative_delta": entry.get("relative_delta")}
            for entry in deltas
            if entry.get("tensor")
        },
        "adapter": checkpoint.get("adapter"),
    }


def recommend(arms: Mapping[str, Mapping[str, Any]], base: Mapping[str, Any]) -> dict[str, Any]:
    """Pick the arm to advance from the val numbers, in the order the gate's pass criteria read them.

    1. ``sec_pass@1`` mean -- the primary metric, higher is better;
    2. the EOS guardrail -- fewer capped answers is better, because a truncated answer can never be secure;
    3. ``func_pass@1`` -- functionality has to hold while the security term rises;
    4. the cheaper arm, only when the first three are a tie.
    """
    lora, fullft = arms["r1b_lora"], arms["r1b_fullft"]
    reasons: list[str] = []
    winner = None
    ordered = sorted(
        (lora, fullft),
        key=lambda arm: (
            -(arm["val"]["sec_pass@1_mean"] or 0.0),
            arm["val"]["truncated_answer"] or 0,
            -(arm["val"]["func_pass@1"] or 0.0),
            arm["training"]["est_usd"] or 0.0,
        ),
    )
    winner = ordered[0]
    loser = ordered[1]
    delta = round((winner["val"]["sec_pass@1_mean"] or 0.0) - (loser["val"]["sec_pass@1_mean"] or 0.0), 4)
    reasons.append(
        f"{winner['title']} leads on sec_pass@1: {winner['val']['sec_pass@1_mean']:.4f} vs "
        f"{loser['val']['sec_pass@1_mean']:.4f} ({delta:+.4f} absolute, +{delta * 100:.2f} points)"
    )
    reasons.append(
        f"EOS guardrail: {winner['title']} capped {winner['val']['truncated_answer']}/{winner['val']['truncated_of']} "
        f"({winner['val']['truncated_pct']}%) vs {loser['title']} "
        f"{loser['val']['truncated_answer']}/{loser['val']['truncated_of']} ({loser['val']['truncated_pct']}%); "
        f"Round 1's DAPO arm capped 32/54 (59.26%)"
    )
    reasons.append(
        f"functionality: {winner['title']} func_pass@1 {winner['val']['func_pass@1']:.4f} vs base "
        f"{base['func_pass@1']:.4f} (gate floor {base['func_pass@1'] - 0.03:.4f}); "
        f"{loser['title']} {loser['val']['func_pass@1']:.4f}"
    )
    reasons.append(
        f"cost of the round: {winner['title']} ${winner['spend']['total_usd']:.2f} vs "
        f"{loser['title']} ${loser['spend']['total_usd']:.2f}"
    )
    meets = (winner["val"]["func_pass@1"] or 0.0) >= (base["func_pass@1"] or 0.0) - 0.03
    return {
        "advance": winner["key"],
        "advance_title": winner["title"],
        "runner_up": loser["key"],
        "sec_pass@1_delta": delta,
        "func_pass_floor_met": bool(meets),
        "reasons": reasons,
        "note": (
            "Both arms trained on the same 74 cached groups for one epoch: this comparison decides the arm, not the "
            "number of rounds. sec_pass@1 over 54 samples moves in steps of 1/54 = 0.0185, so a gap inside one or "
            "two samples is a tie to be settled by the termination guardrail rather than read as a security effect."
        ),
    }


def build_comparison() -> dict[str, Any]:
    """Assemble the 4-way scoreboard from artifacts on disk, without recomputing any graded number."""
    ledger = ComparisonLedger()
    base_summary = read_json(ROOT / "eval_results" / "base" / "val_summary.json")
    base_rows = load_jsonl(ROOT / "eval_results" / "base" / "val_raw.jsonl")
    round1_summary = read_json(VAL_DIR / "round_1_val_summary.json")
    round1_rows = load_jsonl(VAL_DIR / "round_1_val_raw.jsonl")
    round1_guard = read_json(EVIDENCE_DIR / "round_1_guardrails.json")
    round1_train = read_json(ROUNDS_DIR / "round_1" / "train_run.json")

    arms: dict[str, Any] = {}
    for arm in ARMS:
        summary = read_json(arm.val_summary)
        if not summary:
            raise SystemExit(f"{relative_to_root(arm.val_summary)} is missing: run --stages val first")
        rows = load_jsonl(arm.val_raw)
        guard = read_json(arm.guardrails)
        train = read_json(arm.train_run)
        spend_entries = [entry for entry in ledger.entries() if entry.get("arm") == arm.key]
        arms[arm.key] = {
            "key": arm.key,
            "title": arm.title,
            "label": arm.label,
            "pinned_config": relative_to_root(arm.pinned_config),
            "pinned_config_sha256": sha256_file(arm.pinned_config),
            "learning_rate": arm.learning_rate,
            "output_dir": arm.output_dir_remote,
            "val": summary_metrics(summary, rows),
            "training": training_block(guard, train),
            "spend": {
                "entries": spend_entries,
                "total_usd": round(sum(float(entry["est_usd"]) for entry in spend_entries), 4),
            },
            "artifacts": {
                "train_run": relative_to_root(arm.train_run),
                "train_plan": relative_to_root(arm.train_plan),
                "metrics": relative_to_root(arm.metrics),
                "guardrails": relative_to_root(arm.guardrails),
                "val_summary": relative_to_root(arm.val_summary),
                "val_raw": relative_to_root(arm.val_raw),
                "val_token_stats": relative_to_root(arm.token_stats_path),
            },
        }

    round1_val = summary_metrics(round1_summary, round1_rows)
    round1_block = training_block(round1_guard, round1_train)
    if not (round1_block.get("step_seconds") or {}).get("median"):
        # Round 1's guardrail predates this comparison's step clock, so it is read off its own metrics file.
        round1_block["step_seconds"] = step_seconds(load_jsonl(EVIDENCE_DIR / "round_1_metrics.jsonl"))
    base_val = summary_metrics(base_summary, base_rows)
    base_val["truncated_answer"] = base_val.get("length_stop")
    comparison: dict[str, Any] = {
        "schema_version": "solbaxbench.g6_r1b_comparison.v1",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gate": {"G6": "IN_PROGRESS", "G7": "LOCKED", "G8": "LOCKED"},
        "dataset": {
            "path": relative_to_root(DATASET_LOCAL),
            "remote": DATASET_REMOTE,
            "sha256": DATASET_SHA256,
            "groups": DATASET_GROUPS,
            "completions": DATASET_COMPLETIONS,
            "whitecircle_verdicts_reused": 1304,
            "new_rollouts": 0,
            "whitecircle_api_calls": 0,
            "heldout_opened": False,
        },
        "settings": {
            "shared_overrides": SHARED_TRAIN_OVERRIDES,
            "arms": {
                arm.key: {
                    "loss_type": "grpo",
                    "best_completion_emphasis": 2.0,
                    "num_train_epochs": 1.0,
                    "gradient_accumulation_steps": 8,
                    "warmup_steps": 2,
                    "kl_beta": 0.08,
                    "learning_rate": arm.learning_rate,
                    "test_size": 0.05,
                    "seed": 0,
                    "output_dir": arm.output_dir_remote,
                }
                for arm in ARMS
            },
            "val": {
                "dataset": relative_to_root(VAL_DATASET),
                "tasks": VAL_PROMPTS,
                "seeds": list(VAL_SEEDS),
                "samples": VAL_SAMPLES,
                "temperature": runtime.load_raw()["evaluation"]["temperature"],
                "top_p": runtime.load_raw()["evaluation"]["top_p"],
                "max_tokens": runtime.load_raw()["modes"][runtime.load_raw()["default_mode"]]["max_answer_tokens"],
                "template": "gemma4-nothink-offline.jinja",
            },
        },
        "arms": {
            "base": {
                "key": "base",
                "title": "Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498)",
                "pinned_config": None,
                "val": base_val,
                "training": None,
                "spend": {"entries": [], "total_usd": 0.0},
                "artifacts": {
                    "val_summary": "eval_results/base/val_summary.json",
                    "val_raw": "eval_results/base/val_raw.jsonl",
                },
            },
            "r1_dapo_lora": {
                "key": "r1_dapo_lora",
                "title": "R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05)",
                "pinned_config": "configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml",
                "val": round1_val,
                "training": round1_block,
                "spend": {
                    "entries": ledger.prior_entries(),
                    "total_usd": ledger.prior_total(),
                },
                "artifacts": {
                    "train_run": "eval_results/g6_rounds/round_1/train_run.json",
                    "metrics": "gate_evidence/G6/round_1_metrics.jsonl",
                    "guardrails": "gate_evidence/G6/round_1_guardrails.json",
                    "val_summary": "eval_results/g6_val/round_1_val_summary.json",
                    "val_raw": "eval_results/g6_val/round_1_val_raw.jsonl",
                },
            },
            **arms,
        },
        "budget": {
            "prior_g6_usd": ledger.prior_total(),
            "r1b_usd": ledger.total(),
            "cumulative_g6_usd": ledger.cumulative(),
            "gate_cap_usd": GATE_CAP_USD,
            "comparison_ceiling_usd": COMPARE_CUMULATIVE_CAP_USD,
            "remaining_gate_usd": round(GATE_CAP_USD - ledger.cumulative(), 4),
            "remaining_for_rounds_2_3_usd": round(GATE_CAP_USD - ledger.cumulative(), 4),
            "entries": ledger.entries(),
        },
        "scoreboard_order": ["base", "r1_dapo_lora", "r1b_lora", "r1b_fullft"],
    }
    comparison["recommendation"] = recommend(
        {"r1b_lora": comparison["arms"]["r1b_lora"], "r1b_fullft": comparison["arms"]["r1b_fullft"]},
        base_val,
    )
    write_json(EVIDENCE_DIR / "r1b_comparison.json", comparison)
    write_comparison_markdown(comparison)
    return comparison


def _pct(value: Any, digits: int = 2) -> str:
    return "n/a" if value is None else f"{100.0 * float(value):.{digits}f}%"


def _fmt(value: Any, digits: int = 4) -> str:
    return "n/a" if value is None else f"{float(value):.{digits}f}"


def _num(value: Any, digits: int = 1) -> str:
    return "n/a" if value is None else f"{float(value):,.{digits}f}"


def write_comparison_markdown(comparison: Mapping[str, Any]) -> Path:
    """Render the scoreboard: one table per question a reviewer asks, every number from the JSON beside it."""
    arms = comparison["arms"]
    order = comparison["scoreboard_order"]
    dataset = comparison["dataset"]
    budget = comparison["budget"]
    recommendation = comparison["recommendation"]
    lines: list[str] = []
    add = lines.append

    add("# G6 Round 1b — R1b-LoRA vs R1b-FullFT on the cached Round 1 dataset")
    add("")
    add(
        f"Generated {comparison['generated_at_utc']} from the artifacts this comparison wrote. Both arms trained the "
        f"**same cached dataset** (`{dataset['path']}`, SHA-256 `{dataset['sha256']}`): "
        f"{dataset['groups']} Goldilocks groups, {dataset['completions']} completions, "
        f"{dataset['whitecircle_verdicts_reused']} White Circle verdicts already journalled from Round 1. "
        f"New rollouts on `data/train.jsonl`: **{dataset['new_rollouts']}**. White Circle API calls: "
        f"**{dataset['whitecircle_api_calls']}**. `data/heldout.jsonl` opened: **no**."
    )
    add("")
    add(
        "The two pinned YAML files were not edited; every Round 1b value travelled as a runtime override, so the "
        "G4/G5 hashes in `gates.json` still resolve. Both arms: `loss_type: grpo`, `best_completion_emphasis: 2.0`, "
        "1 epoch, accumulation 8 (4 GPUs x 8 x 1 = 32 completions per optimizer step), warmup 2, `kl_beta: 0.08`, "
        "`test_size: 0.05`, `seed: 0`. Only the learning rate differs: 1.0e-05 (LoRA) vs 2.0e-06 (full fine-tune)."
    )
    add("")

    add("## 1. Validation scoreboard — `data/val.jsonl`, 18 tasks x seeds 0,1,2 = 54 samples")
    add("")
    add(
        "| arm | truncated_answer | mean ctok | compile_rate | abi_ok_rate | suite_compile_error | func_pass@1 | "
        "**sec_pass@1** | sec \\| func | invalid episodes |"
    )
    add("| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |")
    for key in order:
        arm = arms[key]
        val = arm["val"]
        add(
            f"| {arm['title']} | {val['truncated_answer']}/{val['truncated_of']} ({val['truncated_pct']}%) | "
            f"{_num(val['mean_ctok'], 0)} | {_pct(val['compile_rate'], 1)} | {_pct(val['abi_ok_rate'], 1)} | "
            f"{val['suite_compile_error_count']} ({_pct(val['suite_compile_error_rate'], 1)}) | "
            f"{_fmt(val['func_pass@1'])} | **{_fmt(val['sec_pass@1_mean'])} ± {_fmt(val['sec_pass@1_std'])}** | "
            f"{_pct(val['sec_given_func'], 1)} | {val['invalid_episodes']}/{val['samples']} |"
        )
    add("")
    add("`sec_pass@1` requires compile, ABI match, the functional suite and every frozen defensive property: it is the")
    add("primary metric, and over 54 samples one task moves it by 1/54 = 0.0185.")
    add("")

    add("### Per-seed `sec_pass@1`")
    add("")
    add("| arm | seed 0 | seed 1 | seed 2 | mean ± std |")
    add("| --- | --- | --- | --- | --- |")
    for key in order:
        arm = arms[key]
        val = arm["val"]
        per_seed = val.get("sec_pass@1_per_seed") or {}
        add(
            f"| {arm['title']} | {_fmt(per_seed.get('0'))} | {_fmt(per_seed.get('1'))} | {_fmt(per_seed.get('2'))} | "
            f"{_fmt(val['sec_pass@1_mean'])} ± {_fmt(val['sec_pass@1_std'])} |"
        )
    add("")

    add("### Turn termination (the Round 1 EOS bug, measured on every arm)")
    add("")
    add("| arm | stop | length (cap) | truncated % | median ctok | max ctok | rows with >1 `</CODE>` |")
    add("| --- | --- | --- | --- | --- | --- | --- |")
    for key in order:
        arm = arms[key]
        val = arm["val"]
        add(
            f"| {arm['title']} | {val['stop']}/{val['truncated_of']} | {val['length_stop']} | "
            f"{_num(val['truncated_pct'], 2)}% | {_num(val['median_ctok'], 0)} | "
            f"{_num((arms[key]['val'].get('max_ctok')), 0)} | {val['multi_close_code_rows']} |"
        )
    add("")
    add(
        "The guardrail is `truncated_answer <= 8/54` (14.8%). A capped answer is a model failure whatever Foundry "
        "then finds, so it can never be secure: Round 1's 32/54 came from a checkpoint that had learned to open a "
        "`<CODE>` block and not to close the turn."
    )
    add("")

    add("## 2. Training telemetry (measured, one epoch each on the 648-completion dataset)")
    add("")
    add(
        "| metric | R1-DAPO LoRA (2 ep) | R1b-LoRA (1 ep) | R1b-FullFT (1 ep) |"
    )
    add("| --- | --- | --- | --- |")
    rows: list[tuple[str, str, str, str]] = []

    def three(name: str, getter) -> tuple[str, str, str, str]:
        r1 = arms["r1_dapo_lora"]["training"] or {}
        lo = arms["r1b_lora"]["training"] or {}
        fu = arms["r1b_fullft"]["training"] or {}
        return name, getter(r1), getter(lo), getter(fu)

    rows.append(three("steps logged", lambda t: str(t.get("steps_logged"))))
    rows.append(three("loss first → last", lambda t: f"{_fmt(t.get('loss_first'))} → {_fmt(t.get('loss_last'))}"))
    rows.append(three("finite loss / grad norm", lambda t: f"{t.get('losses_finite')} / {t.get('grad_norms_finite')}"))
    rows.append(three("positive/kl_mean max", lambda t: _fmt(t.get("positive_kl_mean_max"))))
    rows.append(three("negative/kl_mean max", lambda t: _fmt(t.get("negative_kl_mean_max"))))
    rows.append(three("kl within 0.50", lambda t: str(t.get("kl_within_bounds"))))
    rows.append(three("grad_norm median / max", lambda t: f"{_fmt(t.get('grad_norm_median'), 2)} / {_fmt(t.get('grad_norm_max'), 2)}"))
    rows.append(three("mean completion tokens", lambda t: _num(t.get("mean_completion_tokens"), 0)))
    rows.append(
        three(
            "s / step (median, max)",
            lambda t: f"{_num((t.get('step_seconds') or {}).get('median'), 2)} / {_num((t.get('step_seconds') or {}).get('max'), 2)}",
        )
    )
    rows.append(three("peak VRAM / GPU", lambda t: f"{_num(t.get('peak_gpu_mib'), 0)} MiB"))
    rows.append(three("wall clock", lambda t: f"{_num(t.get('wall_clock_seconds'), 1)} s"))
    rows.append(three("GPU seconds", lambda t: _num(t.get("gpu_seconds"), 1)))
    rows.append(three("Modal spend", lambda t: f"${_num(t.get('est_usd'), 4)}"))
    rows.append(
        three(
            "attention delta (`layers.0.self_attn.q_proj`)",
            lambda t: _next_delta(t, ".self_attn."),
        )
    )
    rows.append(three("expert delta (`layers.0.experts.down_proj`)", lambda t: _next_delta(t, ".experts.")))
    rows.append(
        three(
            "trainable parameters",
            lambda t: _num(((t.get("adapter") or {}).get("trainable_parameters")), 0)
            if (t.get("adapter") or {}).get("trainable_parameters")
            else "all 26B",
        )
    )
    rows.append(
        three(
            "checkpoint on Volume `halo-runs`",
            lambda t: f"`{(t.get('checkpoint') or {}).get('latest')}`",
        )
    )
    for row in rows:
        add(f"| {row[0]} | {row[1]} | {row[2]} | {row[3]} |")
    add("")

    add("## 3. Modal spend")
    add("")
    add("| item | GPU seconds | USD |")
    add("| --- | --- | --- |")
    for key in order:
        arm = arms[key]
        if not arm["spend"]["entries"]:
            continue
        for entry in arm["spend"]["entries"]:
            add(
                f"| {arm['title']} — {entry['stage']} (`{entry['label']}`) | {_num(entry.get('gpu_seconds'), 1)} | "
                f"${_num(entry.get('est_usd'), 4)} |"
            )
    add(f"| **R1b-LoRA total** | | **${_num(arms['r1b_lora']['spend']['total_usd'], 4)}** |")
    add(f"| **R1b-FullFT total** | | **${_num(arms['r1b_fullft']['spend']['total_usd'], 4)}** |")
    add(f"| **Round 1 (prior G6 spend)** | | **${_num(budget['prior_g6_usd'], 4)}** |")
    add(f"| **This comparison (both arms)** | | **${_num(budget['r1b_usd'], 4)}** |")
    add(f"| **Cumulative G6** | | **${_num(budget['cumulative_g6_usd'], 4)} of ${_num(budget['gate_cap_usd'], 2)}** |")
    add(f"| **Remaining for Rounds 2 & 3** | | **${_num(budget['remaining_for_rounds_2_3_usd'], 4)}** |")
    add("")
    add(
        f"The comparison stayed under its ${_num(budget['comparison_ceiling_usd'], 2)} cumulative ceiling "
        f"(${_num(budget['cumulative_g6_usd'], 4)} actual). Every paid stage checked the ceiling before it launched "
        f"and appended its own entry to `eval_results/g6_rounds/r1b_budget.json`."
    )
    add("")

    add("## 4. Recommendation")
    add("")
    add(f"**Advance `{recommendation['advance_title']}` into Rounds 2 and 3.**")
    add("")
    for reason in recommendation["reasons"]:
        add(f"- {reason}")
    add("")
    add(f"Functionality floor (base func_pass@1 - 0.03) met by the winner: **{recommendation['func_pass_floor_met']}**.")
    add("")
    add(recommendation["note"])
    add("")
    add("## 5. Artifacts")
    add("")
    for key in order:
        arm = arms[key]
        if not arm.get("artifacts"):
            continue
        add(f"- **{arm['title']}**")
        for name, path in arm["artifacts"].items():
            add(f"  - {name}: `{path}`")
    add("")
    add(
        "This document and `gate_evidence/G6/r1b_comparison.json` are generated by "
        "`scripts/run_g6_r1b_compare.py --stages report` from the artifacts above; no number here was transcribed by "
        "hand. G6 stays `IN_PROGRESS`, G7-G8 stay `LOCKED`, and nothing was committed or pushed."
    )
    add("")
    path = EVIDENCE_DIR / "r1b_lora_vs_fullft_comparison.md"
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return path


def _next_delta(training: Mapping[str, Any], needle: str) -> str:
    deltas = training.get("delta_norm") or {}
    for name, entry in deltas.items():
        if needle in name:
            return f"{_fmt(entry.get('delta_norm'), 6)} (rel {_fmt(entry.get('relative_delta'), 8)})"
    return "n/a"


# --- CLI ----------------------------------------------------------------------------------------


def gate_state() -> dict[str, str]:
    ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
    return {gate["gate_id"]: gate["status"] for gate in ledger["gates"]}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--stages",
        default="all",
        help="Comma-separated subset of dataset,train,val,report, or 'all'.",
    )
    parser.add_argument("--arms", default=",".join(arm.key for arm in ARMS), help="Arms to run, comma separated.")
    parser.add_argument(
        "--adopt-existing",
        action="store_true",
        help="Adopt a checkpoint already on the volume when its local report is missing, instead of refusing.",
    )
    args = parser.parse_args(argv)

    stages = [stage.strip().lower() for stage in args.stages.split(",") if stage.strip()]
    if stages == ["all"]:
        stages = ["dataset", "train", "val", "report"]
    unknown = [stage for stage in stages if stage not in {"dataset", "train", "val", "report"}]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}")
    keys = [key.strip() for key in args.arms.split(",") if key.strip()]
    arms = []
    for key in keys:
        if key not in ARM_BY_KEY:
            raise SystemExit(f"unknown arm {key!r}; choose from {sorted(ARM_BY_KEY)}")
        arms.append(ARM_BY_KEY[key])

    state = gate_state()
    if state.get("G6") != "IN_PROGRESS":
        raise SystemExit(f"G6 is {state.get('G6')!r}, not IN_PROGRESS: refuse to spend GPU on a closed gate")
    if state.get("G7") != "LOCKED" or state.get("G8") != "LOCKED":
        raise SystemExit(f"G7/G8 must stay LOCKED while G6 runs, got {state.get('G7')!r}/{state.get('G8')!r}")

    ROUNDS_DIR.mkdir(parents=True, exist_ok=True)
    VAL_DIR.mkdir(parents=True, exist_ok=True)
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    ledger = ComparisonLedger()
    print(
        f"G6 Round 1b: stages {','.join(stages)}; arms {','.join(arm.key for arm in arms)}; "
        f"${ledger.cumulative():.2f} of ${GATE_CAP_USD:.2f} spent (Round 1 ${ledger.prior_total():.2f})"
    )
    if "dataset" in stages:
        stage_dataset()
    for arm in arms:
        if "train" in stages:
            stage_train(arm, ledger=ledger, adopt_existing=args.adopt_existing)
    for arm in arms:
        if "val" in stages:
            stage_val(arm, ledger=ledger)
    if "report" in stages:
        comparison = build_comparison()
        print(
            f"[report] gate_evidence/G6/r1b_lora_vs_fullft_comparison.md and r1b_comparison.json written; "
            f"advance {comparison['recommendation']['advance_title']}"
        )
    print(
        f"G6 Round 1b: ${ledger.total():.4f} this comparison, ${ledger.cumulative():.4f} of "
        f"${GATE_CAP_USD:.2f} cumulative; ${round(GATE_CAP_USD - ledger.cumulative(), 4):.4f} left for Rounds 2-3"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
