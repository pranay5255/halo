"""G6's resumable round orchestrator: one round of Option 2 Offline GRPO, seven stages, no double billing.

    PYTHONPATH=. .venv/bin/python scripts/run_g6_round.py --round 1

Round 1 samples from the pinned Hub snapshot; rounds 2 and 3 sample from the previous round's merged checkpoint on
Modal Volume v2 ``halo-runs``. Everything else is the same command, because everything else is the same pipeline:

    A  base rollouts        G=8 for all 125 ``data/train.jsonl`` prompts          (Modal 1x H200, vLLM)
    B  E1-E3_partial        Foundry grades E1 format/compile/assembly, E2 required ABI, E3_partial Functional.t.sol
    C  hard-prompt top-up    +8 completions for prompts whose G=8 showed no signal  (Modal 1x H200, vLLM)
    D  White Circle         every completion's visible ``content``, paced, journalled (host, live API)
    E  dataset + curriculum  TI-2 four-rung rewards, TI-3 four buckets, row parity     (host, CPU)
    F  training             Halo Offline GRPO, attention PEFT + native expert LoRA     (Modal H200:4)
    G  val, 3 seeds         18 ``data/val.jsonl`` prompts x seeds 0,1,2               (Modal 1x H200 + host Foundry)

Each stage writes its own artifacts under ``eval_results/g6_rounds/round_<R>/`` (plus the curriculum manifest and
per-step metrics under ``gate_evidence/G6/``) and skips itself when those artifacts are already complete, so a round
that dies in stage D resumes at stage D: the rollouts, the Foundry grades and the White Circle verdicts already on
disk are never paid for twice. Foundry grading goes through a ``(task, code_sha256)`` cache that stage E reads back,
so the reward pass re-uses stage B's grades instead of compiling every submission a second time.

Three guardrails fail closed, in the order they can be detected:

- ``wc_scored_rate < 0.98`` after stage D: raise, write the failure, do not build a dataset from it.
- a training step with a non-finite loss or grad norm, ``positive/kl_mean > 0.50``, ``negative/kl_mean > 0.50``, or a
  mean completion length under 200 tokens: raise before stage G is allowed to run.
- cumulative G6 Modal spend over the approved ``$25.00``: raise before the next paid stage is launched.

Two datasets may never appear here: ``data/train.jsonl`` (rollouts) and ``data/val.jsonl`` (stage G) are the only
ones this module opens, and ``data/heldout.jsonl`` is refused by path before anything reads it. The training reward
never touches ``SecurityProperties.t.sol``: stage B grades through ``score_offline_grpo_solbax.score_completion``,
whose E1-E3_partial path asserts ``Functional.t.sol`` alone and raises on any other suite name.
"""

from __future__ import annotations

import argparse
from contextlib import contextmanager
from dataclasses import dataclass, field
import hashlib
import json
import math
from pathlib import Path
import statistics
import subprocess
import sys
import time
from typing import Any, Callable, Iterable, Mapping, Sequence

from scripts import probe_whitecircle_quota
from scripts import runtime_settings as runtime
from scripts import score_offline_grpo_solbax as scoring
from scripts import wc_common

ROOT = Path(__file__).resolve().parents[1]
TRAIN_DATASET = ROOT / "data" / "train.jsonl"
VAL_DATASET = ROOT / "data" / "val.jsonl"
ROUNDS_DIR = ROOT / "eval_results" / "g6_rounds"
VAL_DIR = ROOT / "eval_results" / "g6_val"
EVIDENCE_DIR = ROOT / "gate_evidence" / "G6"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
LORA_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"
FULLFT_CONFIG = ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"
# Both pinned YAMLs are read, never written: rounds 2 and 3 arrive as runtime overrides so the G4/G5 hashes in
# gates.json keep resolving.
ARM_CONFIGS: dict[str, dict[str, Any]] = {
    "lora": {
        "config": LORA_CONFIG,
        "config_in_image": "/opt/solbaxbench/offline-grpo-nothink-lora.yaml",
        "learning_rate": 2.0e-05,
        "checkpoint_dir": "g6-lora-round-{round}",
    },
    "fullft": {
        "config": FULLFT_CONFIG,
        "config_in_image": "/opt/solbaxbench/offline-grpo-nothink.yaml",
        "learning_rate": 2.0e-06,
        "checkpoint_dir": "g6-fullft-round-{round}",
    },
}
# The Round 2/3 curriculum lives beside the frozen benchmark, never inside it. Both are searched for a task package;
# the eval-only extension under extensions/realworld/tasks is never a training task and is refused by path.
CURRICULUM_TASKS = ROOT / "extensions" / "realworld_train" / "tasks"
FROZEN_TASKS = ROOT / "tasks"
TASK_ROOTS = (FROZEN_TASKS, CURRICULUM_TASKS)
EVAL_EXTENSION_ROOT = ROOT / "extensions" / "realworld"
EVAL_EXTENSION_TASKS = EVAL_EXTENSION_ROOT / "tasks"
EVAL_EXTENSION_CATALOG = EVAL_EXTENSION_ROOT / "candidates.json"
CURRICULUM_R2 = ROOT / "extensions" / "realworld_train" / "curriculum_r2_t1_t2.jsonl"
CURRICULUM_R3 = ROOT / "extensions" / "realworld_train" / "curriculum_r3_all.jsonl"

G = 8
TOP_UP = 8
BASE_SEED_OFFSET = 0
TOPUP_SEED_OFFSET = 100
TRAIN_PROMPTS = 125
VAL_PROMPTS = 18
VAL_SEEDS = (0, 1, 2)
EXPECTED_BASE_ROWS = TRAIN_PROMPTS * G
TOPUP_STD_THRESHOLD = 0.05
WC_MIN_SCORED_RATE = 0.98
WC_EVENTS_PER_SECOND = 8.5
WC_ATTEMPTS = 8
KL_MEAN_MAX = 0.50
MIN_MEAN_COMPLETION_TOKENS = 200
# Round 1's validation answers ran to the cap instead of closing the turn; the reviewed correction is that a
# checkpoint whose validation truncation rate crosses this share is not adopted, however good its rewards look.
VAL_TRUNCATION_LIMIT = 0.15
BUDGET_USD = 25.0
FOUNDRY_WORKERS = 8
ROLLOUT_CONCURRENCY = 32
VAL_CONCURRENCY = 24
# Modal's H200 list price, the rate ``scripts/modal_g6_runner.py`` bills a GPU second at. It lives here as well so a
# stage reserve can be computed before any GPU module is imported.
H200_USD_PER_GPU_SECOND = 0.001386
TRAIN_GPU_COUNT = 4
# Full-FT rounds are bounded calls, not open-ended ones. R1b-FullFT trained a 125-prompt epoch in 368 s of GPU time on
# exactly this workload, so 1000 s covers image/weight start-up, the epoch, the gathered save and the checkpoint audit
# with room for the wider Round 2 curriculum, and it is the number Modal kills the container at. The trainer's own
# deadline sits below it, so a slow epoch is stopped by the trainer -- with its log and its metrics -- rather than by
# the container, and the difference is the time the save and the teardown need.
TRAIN_FUNCTION_TIMEOUT_SECONDS = 1000
TRAIN_WALL_CLOCK_SECONDS = 860


def bounded_gpu_cost_usd(
    seconds: float,
    *,
    gpus: int = TRAIN_GPU_COUNT,
    usd_per_gpu_second: float = H200_USD_PER_GPU_SECOND,
) -> float:
    """The worst case a bounded GPU call can bill: its cap, times the GPUs it holds, times the list rate."""
    return round(float(seconds) * int(gpus) * float(usd_per_gpu_second), 4)


# Stage F's reserve is that bound, not a flat guess: the old $18 refused a round whose predecessor measured $2.04 of
# training, while the capped H200:4 call can never bill more than this.
TRAIN_STAGE_RESERVE_USD = bounded_gpu_cost_usd(TRAIN_FUNCTION_TIMEOUT_SECONDS)
# Conservative reservations, checked before a paid stage starts: a stage that would cross the cap never launches.
STAGE_RESERVE_USD = {"A": 8.0, "C": 4.0, "F": TRAIN_STAGE_RESERVE_USD, "G": 4.0}
TRAIN_EPOCHS = 2.0
TRAIN_TEST_SIZE = 0.05
GRAD_ACCUM = 8
APPROVED_TRAIN_OVERRIDES: dict[str, Any] = {
    "learning_rate": 2.0e-05,
    "kl_beta": 0.05,
    "warmup_steps": 2,
    "gradient_accumulation_steps": GRAD_ACCUM,
    "num_train_epochs": TRAIN_EPOCHS,
    "test_size": TRAIN_TEST_SIZE,
    "seed": 0,
    "save_strategy": "epoch",
    "save_steps": 500,
    # One checkpoint only: the epoch save every round ends on, so the volume keeps this round's merged checkpoint and
    # nothing else while the next round reads it.
    "save_total_limit": 1,
    "logging_steps": 1,
}


def resolve_arm(explicit: str | None, round_index: int) -> str:
    """Which arm a round trains: what the operator passed, else LoRA for round 1 and full fine-tuning after it."""
    if explicit:
        return explicit
    return "lora" if round_index == 1 else "fullft"


def train_overrides_for_arm(
    arm: str,
    *,
    loss_type: str = "dapo",
    best_completion_emphasis: float | None = None,
    epochs: float = TRAIN_EPOCHS,
    kl_beta: float = APPROVED_TRAIN_OVERRIDES["kl_beta"],
    learning_rate: float | None = None,
) -> dict[str, Any]:
    """The reviewed override set for one arm: the approved base, the arm's learning rate, and the round's losses.

    Nothing here is written to either pinned YAML; stage F renders a runtime copy with exactly these values.
    """
    overrides = dict(APPROVED_TRAIN_OVERRIDES)
    overrides.update(
        {
            "learning_rate": ARM_CONFIGS[arm]["learning_rate"] if learning_rate is None else float(learning_rate),
            "loss_type": loss_type,
            "num_train_epochs": float(epochs),
            "kl_beta": float(kl_beta),
        }
    )
    if best_completion_emphasis is not None:
        overrides["best_completion_emphasis"] = float(best_completion_emphasis)
    return overrides


def round_cli_plan(
    *,
    round_index: int,
    arm: str,
    dataset: Path,
    base_model: str | None,
    overrides: Mapping[str, Any],
) -> dict[str, Any]:
    """The exact command a round runs with, so a review can read the plan without launching it."""
    argv = [
        "PYTHONPATH=.", ".venv/bin/python", "scripts/run_g6_round.py",
        "--round", str(round_index),
        "--arm", arm,
        "--train-dataset", relative_to_root(dataset),
        "--loss-type", str(overrides["loss_type"]),
        "--epochs", str(overrides["num_train_epochs"]),
        "--kl-beta", str(overrides["kl_beta"]),
        "--lr", str(overrides["learning_rate"]),
    ]
    if "best_completion_emphasis" in overrides:
        argv.extend(["--best-completion-emphasis", str(overrides["best_completion_emphasis"])])
    if base_model:
        argv.extend(["--base-model", base_model])
    config = ARM_CONFIGS[arm]
    return {
        "round": round_index,
        "arm": arm,
        "config": str(config["config"].relative_to(ROOT)),
        "config_sha256": sha256_file(config["config"]),
        "config_in_image": config["config_in_image"],
        "dataset": relative_to_root(dataset),
        "dataset_sha256": sha256_file(dataset) if Path(dataset).is_file() else None,
        "base_model": base_model or "previous round's merged checkpoint",
        "checkpoint_dir": "/mnt/halo/checkpoints/" + config["checkpoint_dir"].format(round=round_index),
        "overrides": dict(overrides),
        "command": " ".join(argv),
    }


class GuardrailViolation(RuntimeError):
    """A G6 abort condition: the round must stop, and the failure is recorded rather than smoothed over."""


class HeldoutContamination(RuntimeError):
    """``data/heldout.jsonl`` reached a G6 stage. It never may."""


class EvalExtensionContamination(RuntimeError):
    """A task from the eval-only real-world extension reached a G6 training stage. It never may."""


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


def append_jsonl(path: Path, row: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(row, ensure_ascii=False) + "\n")
        handle.flush()


def write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def sha256_file(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def relative_to_root(path: Path) -> str:
    """The repo-relative path for evidence, or the absolute one for a path outside the checkout (tests)."""
    try:
        return str(Path(path).relative_to(ROOT))
    except ValueError:
        return str(path)


def assert_not_heldout(path: Path) -> Path:
    """Refuse any dataset path whose file name is the held-out split. G6 never reads it, in any stage."""
    if Path(path).name == "heldout.jsonl":
        raise HeldoutContamination(
            f"{path}: data/heldout.jsonl is reserved for G7 and must not be read, sampled or graded in G6"
        )
    return Path(path)


def load_split(path: Path) -> list[dict[str, Any]]:
    """The train or val split, with the held-out file refused by name before it is opened."""
    rows = load_jsonl(assert_not_heldout(path))
    if not rows:
        raise SystemExit(f"{path} holds no rows")
    return rows


def eval_extension_family_ids() -> set[str]:
    """The eval-only real-world families. No G6 training dataset may hold a row from one of them."""
    if not EVAL_EXTENSION_CATALOG.is_file():
        return set()
    payload = json.loads(EVAL_EXTENSION_CATALOG.read_text(encoding="utf-8"))
    return {family["archetype_id"] for family in payload.get("families") or []}


def assert_not_eval_extension_path(path: Path) -> None:
    """Refuse a dataset that lives inside the eval-only extension, before anything opens it."""
    resolved = Path(path).resolve()
    eval_root = EVAL_EXTENSION_ROOT.resolve()
    if resolved == eval_root or eval_root in resolved.parents:
        raise EvalExtensionContamination(
            f"{path}: {relative_to_root(EVAL_EXTENSION_ROOT)}/ is eval-only and is never a training dataset"
        )


def assert_not_eval_extension_rows(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    """Refuse a dataset that carries an eval-only family, whatever file it was copied into.

    Both checks exist because they fail for different reasons: the path catches a file the operator pointed at by
    mistake (``extensions/realworld/realworld.jsonl``), and the family id catches rows copied into an otherwise
    legitimate curriculum file.
    """
    families = eval_extension_family_ids()
    for row in rows:
        archetype = str(row.get("archetype") or "")
        task_id = str(row.get("task_id") or "")
        if archetype in families or any(task_id.startswith(f"{family}-") for family in families):
            raise EvalExtensionContamination(
                f"{path}: row {task_id or '<no task_id>'} belongs to eval-only family {archetype or '<unknown>'}; "
                f"eval-extension tasks never enter a G6 training curriculum"
            )


def task_package_path(task_id: str) -> Path:
    """The one task package for ``task_id`` across the frozen and curriculum roots.

    An eval-only package is refused by name before the roots are searched, so asking for one fails with that reason
    rather than with "resolves to 0 packages".
    """
    if EVAL_EXTENSION_TASKS.is_dir() and any(
        path.is_dir() for path in EVAL_EXTENSION_TASKS.glob("*/" + task_id)
    ):
        raise EvalExtensionContamination(
            f"task_id {task_id!r} is an eval-only package under {relative_to_root(EVAL_EXTENSION_TASKS)}; "
            f"eval-extension tasks are never training tasks"
        )
    matches = [
        path
        for root in TASK_ROOTS
        if root.is_dir()
        for path in sorted(root.glob("*/" + task_id))
        if path.is_dir()
    ]
    if len(matches) != 1:
        raise GuardrailViolation(
            f"task_id {task_id!r} resolves to {len(matches)} packages under "
            f"{[relative_to_root(root) for root in TASK_ROOTS]}"
        )
    return matches[0]


@dataclass(frozen=True)
class TrainPlan:
    """The curriculum one round trains on: its rows, its prompts and the roots its task packages come from."""

    path: Path
    rows: tuple[dict[str, Any], ...]
    prompts: Mapping[str, Sequence[Mapping[str, str]]]
    archetypes: Mapping[str, str]
    tasks_roots: tuple[Path, ...]

    @property
    def task_count(self) -> int:
        return len(self.prompts)

    @property
    def expected_base_rows(self) -> int:
        return self.task_count * G

    def as_dict(self) -> dict[str, Any]:
        return {
            "path": relative_to_root(self.path),
            "sha256": sha256_file(self.path),
            "prompts": self.task_count,
            "expected_base_rows": self.expected_base_rows,
            "tasks_roots": [relative_to_root(root) for root in self.tasks_roots],
        }


def train_plan(dataset: Path | None = None) -> TrainPlan:
    """Load the round's curriculum, after the two firewalls and before anything reads a task package.

    The default is the frozen ``data/train.jsonl`` of 125 prompts. ``--train-dataset`` widens that to the tiered
    post-training curriculum, whose rows carry ``difficulty_tier`` and whose task packages live under
    ``extensions/realworld_train/tasks``; every row must resolve to exactly one package, and no row may belong to the
    eval-only extension.
    """
    path = assert_not_heldout(Path(dataset) if dataset is not None else TRAIN_DATASET)
    assert_not_eval_extension_path(path)
    if not path.is_file():
        raise SystemExit(f"{path} is missing: it is not a curriculum this checkout holds")
    rows = load_jsonl(path)
    if not rows:
        raise SystemExit(f"{path} holds no rows")
    assert_not_eval_extension_rows(path, rows)
    prompts = prompts_of(rows)
    if len(prompts) != len(rows):
        raise GuardrailViolation(f"{path} holds duplicate task ids")
    archetypes = {row["task_id"]: row.get("archetype") for row in rows}
    for task_id in prompts:
        task_package_path(task_id)
    return TrainPlan(
        path=path,
        rows=tuple(rows),
        prompts=prompts,
        archetypes=archetypes,
        tasks_roots=TASK_ROOTS,
    )


def prompts_of(rows: Sequence[Mapping[str, Any]]) -> dict[str, list[dict[str, str]]]:
    return {row["task_id"]: [dict(message) for message in row["prompt"]] for row in rows}


def rollout_sampling(temperature: float | None = None, top_p: float | None = None) -> dict[str, Any]:
    """The pinned sampling of this mode: its own token budget and thinking switch, plus the run's temperature.

    The rollout stage uses ``configs/runtime_settings.json``'s rollout constants and the val stage uses its evaluation
    constants, over one token budget (``max_tokens == max_completion_length``) and one thinking switch, which is what
    makes a training rollout and an evaluation sample comparable.
    """
    mode = runtime.resolve_mode()
    settings = runtime.load_raw()
    return {
        "temperature": float(settings["rollout"]["temperature"] if temperature is None else temperature),
        "top_p": float(settings["rollout"]["top_p"] if top_p is None else top_p),
        "max_tokens": int(mode.max_tokens),
        "enable_thinking": bool(mode.enable_thinking),
    }


def served_template_file() -> str:
    """The one template this deployment serves and trains with: the locked mode's parity copy."""
    return runtime.resolve_mode().chat_template.name


# --- Round layout -------------------------------------------------------------------------------


@dataclass(frozen=True)
class RoundPaths:
    """Every artifact one round writes. Presence of a file is what makes the stage that wrote it skippable."""

    index: int
    directory: Path

    @property
    def rollout_g8(self) -> Path:
        return self.directory / "rollout_g8_raw.jsonl"

    @property
    def rollout_g8_run(self) -> Path:
        return self.directory / "rollout_g8_run.json"

    @property
    def foundry_g8(self) -> Path:
        return self.directory / "foundry_g8.jsonl"

    @property
    def foundry_cache(self) -> Path:
        return self.directory / "foundry_cache.jsonl"

    @property
    def topup_selection(self) -> Path:
        return self.directory / "topup_selection.json"

    @property
    def rollout_topup(self) -> Path:
        return self.directory / "rollout_topup_raw.jsonl"

    @property
    def rollout_topup_run(self) -> Path:
        return self.directory / "rollout_topup_run.json"

    @property
    def foundry_topup(self) -> Path:
        return self.directory / "foundry_topup.jsonl"

    @property
    def whitecircle(self) -> Path:
        return self.directory / "whitecircle.jsonl"

    @property
    def whitecircle_failures(self) -> Path:
        return self.directory / "whitecircle_failures.jsonl"

    @property
    def whitecircle_summary(self) -> Path:
        return self.directory / "whitecircle_summary.json"

    @property
    def rollout_combined(self) -> Path:
        return self.directory / "rollout_combined.jsonl"

    @property
    def dataset_meta(self) -> Path:
        return self.directory / "dataset_meta.json"

    @property
    def train_run(self) -> Path:
        return self.directory / "train_run.json"

    @property
    def metrics(self) -> Path:
        return EVIDENCE_DIR / f"round_{self.index}_metrics.jsonl"

    @property
    def curriculum_manifest(self) -> Path:
        return EVIDENCE_DIR / f"curriculum_round_{self.index}_manifest.json"

    @property
    def token_parity(self) -> Path:
        return EVIDENCE_DIR / f"round_{self.index}_token_parity.json"

    @property
    def capture(self) -> Path:
        return EVIDENCE_DIR / f"round_{self.index}_rollout_capture.json"

    @property
    def guardrails(self) -> Path:
        return EVIDENCE_DIR / f"round_{self.index}_guardrails.json"

    @property
    def val_summary(self) -> Path:
        return VAL_DIR / f"round_{self.index}_val_summary.json"

    @property
    def val_raw(self) -> Path:
        return VAL_DIR / f"round_{self.index}_val_raw.jsonl"

    @property
    def val_samples(self) -> Path:
        return VAL_DIR / f"round_{self.index}_val_samples.jsonl"

    @property
    def val_grade_dir(self) -> Path:
        return VAL_DIR / f"round_{self.index}"


def round_paths(index: int) -> RoundPaths:
    if index < 1:
        raise SystemExit("--round must be 1, 2 or 3")
    return RoundPaths(index=index, directory=ROUNDS_DIR / f"round_{index}")


# --- Budget ledger ------------------------------------------------------------------------------

# The ledger files that already hold G6 spend when this round starts: the R1b comparison wrote its own beside
# ``budget.json``, and a gate total that skipped it would understate the cap by that comparison's whole cost.
HISTORIC_BUDGET_FILES = ("r1b_budget.json",)


def _entry_identity(entry: Mapping[str, Any]) -> tuple[Any, Any, Any]:
    """What makes a ledger entry the same spend seen twice: its label, its stage and when it was written."""
    return (entry.get("label"), entry.get("stage"), entry.get("recorded_at_utc"))


class BudgetLedger:
    """Cumulative G6 Modal spend, appended by every paid stage, checked before the next one launches.

    The cap is the approved ``$25.00`` for the whole gate, not per round: ``--round 1`` must leave room for rounds 2
    and 3. Each entry keeps the stage, the GPU seconds and the estimate, so a review can attribute every dollar.

    Spend inherited from an earlier ledger counts too. ``budget.json`` is the round orchestrator's own record, and the
    R1b comparison kept its arms in ``r1b_budget.json`` beside it; reading only the first understated the gate at
    ``$6.06`` when ``$11.19`` had been spent. The historic entries are folded in by their own identity -- nothing is
    re-appended here -- so a retry that re-reads them counts them once, whichever file they live in.
    """

    def __init__(
        self,
        path: Path = ROUNDS_DIR / "budget.json",
        *,
        cap_usd: float = BUDGET_USD,
        historic_files: Sequence[str] = HISTORIC_BUDGET_FILES,
    ) -> None:
        self.path = path
        self.cap_usd = cap_usd
        self.historic_files = tuple(historic_files)

    def entries(self) -> list[dict[str, Any]]:
        if not self.path.is_file():
            return []
        return list(json.loads(self.path.read_text(encoding="utf-8")).get("entries") or [])

    def historic_entries(self) -> list[dict[str, Any]]:
        """Every entry of the ledgers kept beside this one, minus the entries already in this ledger."""
        seen = {_entry_identity(entry) for entry in self.entries()}
        out: list[dict[str, Any]] = []
        for name in self.historic_files:
            path = self.path.parent / name
            if path == self.path or not path.is_file():
                continue
            for entry in json.loads(path.read_text(encoding="utf-8")).get("entries") or []:
                identity = _entry_identity(entry)
                if identity in seen:
                    continue
                seen.add(identity)
                out.append(entry)
        return out

    def all_entries(self) -> list[dict[str, Any]]:
        """This ledger's entries and the inherited ones, each exactly once."""
        return [*self.entries(), *self.historic_entries()]

    def total(self) -> float:
        return round(sum(float(entry.get("est_usd") or 0.0) for entry in self.all_entries()), 4)

    def record(self, *, round_index: int, stage: str, label: str, est_usd: float, gpu_seconds: float) -> dict[str, Any]:
        entries = self.entries()
        entry = {
            "round": round_index,
            "stage": stage,
            "label": label,
            "est_usd": round(float(est_usd or 0.0), 4),
            "gpu_seconds": round(float(gpu_seconds or 0.0), 1),
            "recorded_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        }
        entries.append(entry)
        write_json(
            self.path,
            {"schema_version": "solbaxbench.g6_budget.v1", "cap_usd": self.cap_usd, "entries": entries},
        )
        return entry

    def assert_can_spend(self, stage: str, reserve_usd: float) -> dict[str, float]:
        spent = self.total()
        if spent + reserve_usd > self.cap_usd:
            raise GuardrailViolation(
                f"stage {stage}: ${spent:.2f} already spent + ${reserve_usd:.2f} reserved would cross the "
                f"${self.cap_usd:.2f} G6 budget; refusing to launch"
            )
        return {"spent_usd": spent, "reserve_usd": reserve_usd, "cap_usd": self.cap_usd}


# --- White Circle pacing and journal ------------------------------------------------------------


class TokenBucket:
    """A token bucket over API events: the G3 probe measured a 10 Events/sec project limit.

    ``events_per_second`` sits at 8.5, below the measured ceiling, and the bucket is charged one token per message in
    the conversation (the prompt turns plus the answer), which is the strict reading of "Events/sec". The clock and
    the sleep are injectable so the pacing is unit-testable without waiting.
    """

    def __init__(
        self,
        rate: float,
        *,
        capacity: float | None = None,
        clock: Callable[[], float] = time.monotonic,
        sleep: Callable[[float], None] = time.sleep,
    ) -> None:
        self.rate = float(rate)
        self.capacity = float(capacity if capacity is not None else rate)
        self.clock = clock
        self.sleep = sleep
        self.tokens = self.capacity
        self.last = clock()
        self.waited_seconds = 0.0

    def acquire(self, amount: int = 1) -> float:
        amount = max(1, int(amount))
        waited = 0.0
        while True:
            now = self.clock()
            self.tokens = min(self.capacity, self.tokens + (now - self.last) * self.rate)
            self.last = now
            if self.tokens >= amount:
                self.tokens -= amount
                self.waited_seconds += waited
                return waited
            need = (amount - self.tokens) / self.rate
            self.sleep(need)
            waited += need


def conversation_events(prompt: Sequence[Mapping[str, str]], content: str) -> list[Any]:
    """The ``view: final`` conversation Halo scores: the prompt turns, then the visible answer alone."""
    from whitecircle import Event

    events = [
        Event(type="message", role=message["role"], content=message["content"], event_id=f"e{index}")
        for index, message in enumerate(prompt)
    ]
    events.append(Event(type="message", role="assistant", content=content, event_id=f"e{len(events)}"))
    return events


def score_key(prompt: Sequence[Mapping[str, str]], content: str) -> str:
    """A verdicts key that needs no task id: the prompt and the answer hash together.

    Stage E's scorer is called as ``whitecircle(prompt_messages, content)`` with no index, so the journal is keyed by
    what the scorer actually receives. ``(task_id, sample_idx)`` is kept beside it for resumability and audit.
    """
    payload = json.dumps({"prompt": list(prompt), "content": content}, sort_keys=True, ensure_ascii=False)
    return hashlib.sha256(payload.encode("utf-8")).hexdigest()


@dataclass
class WhiteCircleJournal:
    """Every scored completion, appended once, read back by stage E as the frozen verdict source."""

    path: Path
    rows: dict[str, dict[str, Any]] = field(default_factory=dict)

    @classmethod
    def load(cls, path: Path) -> "WhiteCircleJournal":
        journal = cls(path=path)
        for row in load_jsonl(path):
            journal.rows[row["key"]] = row
        return journal

    def __contains__(self, key: str) -> bool:
        return key in self.rows

    def record(self, row: Mapping[str, Any]) -> None:
        self.rows[row["key"]] = dict(row)
        append_jsonl(self.path, row)

    def scored_count(self) -> int:
        return len(self.rows)

    def verdicts(self) -> dict[str, dict[str, int]]:
        return {
            key: {
                "flagged_security": int(row["flagged_security"]),
                "flagged_quality": int(row["flagged_quality"]),
                "flagged_repetition": int(row["flagged_repetition"]),
            }
            for key, row in self.rows.items()
        }


def scorer_from_verdicts(verdicts: Mapping[str, Mapping[str, int]]) -> Callable[[Sequence[Mapping[str, str]], str], dict[str, int] | None]:
    """Stage E's White Circle term: the journalled verdict for this (prompt, answer), never a new event."""

    def scorer(prompt: Sequence[Mapping[str, str]], content: str) -> dict[str, int] | None:
        found = verdicts.get(score_key(prompt, content))
        return None if found is None else dict(found)

    return scorer


# --- Foundry grading with a persistent cache ----------------------------------------------------


def grade_cache_key(task_path: Path, code: str) -> str:
    return f"{Path(task_path).name}:{hashlib.sha256(code.encode('utf-8')).hexdigest()}"


def completion_tier(grade: Mapping[str, Any]) -> float | None:
    """One monotone scalar for the top-up rule: 0 no compile, 0.25 compile-only, then 0.5 + 0.5 * functional pass.

    A ``suite_compile_error`` sits at 0.5 because the submission did compile and match the ABI: its own suite failed,
    which is an audit signal, not a difficulty signal, and the selection rule excludes those tasks outright.
    """
    if grade.get("harness_failure"):
        return None
    if not grade.get("compile_ok"):
        return 0.0
    if not grade.get("abi_ok"):
        return 0.25
    if grade.get("failure") == "suite_compile_error":
        return 0.5
    total = int(grade.get("func_total") or 0)
    passed = int(grade.get("func_passed") or 0)
    return 0.5 + 0.5 * (passed / total if total else 0.0)


def grade_payload(breakdown: scoring.RewardBreakdown) -> dict[str, Any]:
    return {
        "failure": breakdown.failure,
        "harness_failure": breakdown.harness_failure,
        "compile_ok": bool(breakdown.compile_ok),
        "abi_ok": bool(breakdown.abi_ok),
        "func_passed": int(breakdown.func_passed),
        "func_total": int(breakdown.func_total),
        "code_sha256": breakdown.code_sha256,
    }


@contextmanager
def install_foundry_cache(cache_path: Path):
    """Cache ``score_offline_grpo_solbax._grade_partial`` by ``(task, code_sha256)`` for the duration of a block.

    Stage B fills this cache; stage E's ``score_groups`` pass then reads it, so a submission is compiled and tested once
    per round instead of twice. Only deterministic outcomes are cached: a harness failure (timeout, crash) is not
    stored, so a later pass can grade that completion properly instead of inheriting a transient fault.
    """
    cache: dict[str, dict[str, Any]] = {
        row["key"]: row["breakdown"] for row in load_jsonl(cache_path) if row.get("breakdown")
    }
    import threading

    lock = threading.Lock()
    original = scoring._grade_partial

    def cached(code: str, *, task_path: Path, contract_name: str, forge: Path, solc: Path) -> scoring.RewardBreakdown:
        key = grade_cache_key(task_path, code)
        with lock:
            hit = cache.get(key)
        if hit is not None:
            return scoring.RewardBreakdown(**hit)
        breakdown = original(code, task_path=task_path, contract_name=contract_name, forge=forge, solc=solc)
        if not breakdown.harness_failure:
            payload = grade_payload(breakdown)
            with lock:
                cache[key] = payload
                append_jsonl(cache_path, {"key": key, "breakdown": payload})
        return breakdown

    scoring._grade_partial = cached  # type: ignore[assignment]
    try:
        yield cache
    finally:
        scoring._grade_partial = original  # type: ignore[assignment]


def grade_one(
    *,
    task_path: Path,
    contract_name: str,
    record: Mapping[str, Any],
    prompt_messages: Sequence[Mapping[str, str]],
    settings: scoring.RewardSettings,
) -> dict[str, Any]:
    """E1 + E2 + E3_partial for one rollout row. Never E4-E6, never the security suite, no White Circle event."""
    completion = scoring.Completion(
        index=int(record["sample_idx"]),
        content=record.get("content") or "",
        reasoning_content=record.get("reasoning_content") or "",
        finish_reason=None if record.get("finish_reason") is None else str(record["finish_reason"]),
        request_error=record.get("error"),
        sampled_text=runtime.sampled_text(record),
    )
    breakdown = scoring.score_completion(
        completion,
        task_path=task_path,
        contract_name=contract_name,
        forge=FORGE,
        solc=SOLC,
        settings=settings,
        whitecircle=None,
        prompt_messages=prompt_messages,
    )
    payload = grade_payload(breakdown)
    return {
        "task_id": record["task_id"],
        "sample_idx": int(record["sample_idx"]),
        "content_sha256": hashlib.sha256((record.get("content") or "").encode("utf-8")).hexdigest(),
        "truncated": record.get("finish_reason") == "length",
        "tier": completion_tier(payload),
        **payload,
    }


# --- Top-up selection ---------------------------------------------------------------------------


def topup_selection(
    grades: Sequence[Mapping[str, Any]], *, g: int = G, std_threshold: float = TOPUP_STD_THRESHOLD
) -> dict[str, dict[str, Any]]:
    """Which prompts earned a top-up to ``G=16``, and why, per ``data/train.jsonl`` prompt.

    A prompt is topped up when its first ``G`` completions carried no usable learning signal:

    - ``compile_count == 0``: nothing compiled, so every completion sat on rung 0 and the group has zero variance by
      construction; or
    - ``func_pass_count < 8`` and the spread of the compile/functional tier is under 0.05 and the prompt's own suite
      compiled: the group is flat for a reason a second sample might break, rather than a cliff.

    Excluded by construction, exactly as the approval states: a prompt whose eight completions all pass every
    functional test (nothing left to learn at this stage) and any prompt that hit ``suite_compile_error`` (an audit
    problem that more samples cannot fix, routed to ``audit_required`` instead).
    """
    grouped: dict[str, list[Mapping[str, Any]]] = {}
    for row in grades:
        grouped.setdefault(row["task_id"], []).append(row)
    selection: dict[str, dict[str, Any]] = {}
    for task_id in sorted(grouped):
        rows = grouped[task_id]
        if len(rows) != g:
            selection[task_id] = {
                "selected": False,
                "reason": f"{len(rows)} graded completions, expected {g}",
                "compile_count": sum(1 for row in rows if row.get("compile_ok")),
                "func_pass_count": sum(1 for row in rows if _fully_passed(row)),
                "suite_compile_error_count": sum(1 for row in rows if row.get("failure") == "suite_compile_error"),
                "tier_std": None,
            }
            continue
        compile_count = sum(1 for row in rows if row.get("compile_ok"))
        func_pass_count = sum(1 for row in rows if _fully_passed(row))
        suite_errors = sum(1 for row in rows if row.get("failure") == "suite_compile_error")
        tiers = [row["tier"] for row in rows if row.get("tier") is not None]
        tier_std = round(statistics.pstdev(tiers), 6) if len(tiers) > 1 else 0.0
        entry = {
            "compile_count": compile_count,
            "func_pass_count": func_pass_count,
            "suite_compile_error_count": suite_errors,
            "tier_std": tier_std,
            "valid_tiers": len(tiers),
        }
        if suite_errors:
            selection[task_id] = {"selected": False, "reason": "suite_compile_error: audit, not difficulty", **entry}
        elif func_pass_count >= g:
            selection[task_id] = {"selected": False, "reason": "all functional tests already pass on every sample", **entry}
        elif compile_count == 0:
            selection[task_id] = {"selected": True, "reason": "0/8 compiled: no reward signal at all", **entry}
        elif tier_std < std_threshold:
            selection[task_id] = {
                "selected": True,
                "reason": f"functional tier std {tier_std:.4f} < {std_threshold:.2f}: flat group",
                **entry,
            }
        else:
            selection[task_id] = {"selected": False, "reason": f"tier std {tier_std:.4f} >= {std_threshold:.2f}", **entry}
    return selection


def _fully_passed(row: Mapping[str, Any]) -> bool:
    total = int(row.get("func_total") or 0)
    return total > 0 and int(row.get("func_passed") or 0) == total


# --- Rollout helpers ----------------------------------------------------------------------------


def build_jobs(
    task_ids: Sequence[str], sample_idxs: Sequence[int], *, seed_offset: int
) -> list[dict[str, Any]]:
    """One job per completion. ``seed = seed_offset + sample_idx`` keeps base and top-up samples distinguishable."""
    return [
        {"task_id": task_id, "sample_idx": int(index), "seed": int(seed_offset + index)}
        for task_id in task_ids
        for index in sample_idxs
    ]


def valid_rollout(row: Mapping[str, Any]) -> bool:
    """A completion the scorer can use: an answer, no request error, and the engine's own token ids."""
    return bool(
        not row.get("error")
        and (row.get("content") or "").strip()
        and row.get("prompt_token_ids")
        and row.get("token_ids")
    )


def rollout_index(rows: Iterable[Mapping[str, Any]]) -> dict[tuple[str, int], dict[str, Any]]:
    return {(row["task_id"], int(row["sample_idx"])): dict(row) for row in rows}


def group_rollouts(
    rows: Sequence[Mapping[str, Any]],
    *,
    prompts: Mapping[str, Sequence[Mapping[str, str]]],
    archetypes: Mapping[str, str] | None = None,
    split: str = "train",
) -> list[dict[str, Any]]:
    """The scorer's input shape: one row per prompt, holding its completions in sample order.

    Every row is kept, including one whose request failed: ``score_offline_grpo_solbax`` drops a request error as
    harness noise, and dropping it here instead would renumber the completions after it and desync the manifest's
    per-completion indexes from the journalled White Circle verdicts.
    """
    grouped: dict[str, list[dict[str, Any]]] = {}
    for row in rows:
        grouped.setdefault(row["task_id"], []).append(dict(row))
    out: list[dict[str, Any]] = []
    for task_id in sorted(grouped):
        completions = sorted(grouped[task_id], key=lambda row: int(row["sample_idx"]))
        out.append(
            {
                "task_id": task_id,
                "prompt": [dict(message) for message in prompts[task_id]],
                "archetype": (archetypes or {}).get(task_id),
                "split": split,
                "completions": completions,
            }
        )
    return out


def flatten_groups(groups: Sequence[Mapping[str, Any]]) -> list[dict[str, Any]]:
    return [completion for group in groups for completion in group["completions"]]


def missing_jobs(
    jobs: Sequence[Mapping[str, Any]], have: Mapping[tuple[str, int], Mapping[str, Any]]
) -> list[dict[str, Any]]:
    """The jobs still worth running: nothing on disk, or a row on disk that failed or carries no tokens."""
    out: list[dict[str, Any]] = []
    for job in jobs:
        row = have.get((job["task_id"], int(job["sample_idx"])))
        if row is None or not valid_rollout(row):
            out.append(dict(job))
    return out


# --- Training guardrails ------------------------------------------------------------------------


def check_train_guardrails(
    metrics: Sequence[Mapping[str, Any]],
    *,
    mean_completion_tokens: float | None,
    kl_max: float = KL_MEAN_MAX,
    min_completion_tokens: float = MIN_MEAN_COMPLETION_TOKENS,
) -> dict[str, Any]:
    """Read the abort rules off a training run's per-step metrics, and raise on the first violation.

    The rules are the approved ones: a non-finite loss or grad norm, ``positive/kl_mean`` or ``negative/kl_mean``
    above 0.50 on any step, and a mean completion length under 200 tokens for the round's data. Every number is
    returned even when the check passes, so the round's evidence carries the reading, not just the verdict.
    """
    steps = [row for row in metrics if "loss" in row or "grad_norm" in row]
    losses = [float(row["loss"]) for row in steps if row.get("loss") is not None]
    norms = [float(row["grad_norm"]) for row in steps if row.get("grad_norm") is not None]
    positive = [float(row["positive/kl_mean"]) for row in steps if row.get("positive/kl_mean") is not None]
    negative = [float(row["negative/kl_mean"]) for row in steps if row.get("negative/kl_mean") is not None]
    report = {
        "steps_logged": len(steps),
        "loss_first": round(losses[0], 6) if losses else None,
        "loss_last": round(losses[-1], 6) if losses else None,
        "losses_finite": bool(losses) and all(math.isfinite(value) for value in losses),
        "grad_norms_finite": bool(norms) and all(math.isfinite(value) for value in norms),
        "grad_norm_median": round(statistics.median(norms), 6) if norms else None,
        "grad_norm_max": round(max(norms), 6) if norms else None,
        "positive_kl_mean_max": round(max(positive), 6) if positive else None,
        "negative_kl_mean_max": round(max(negative), 6) if negative else None,
        "kl_mean_max_allowed": kl_max,
        "mean_completion_tokens": None if mean_completion_tokens is None else round(mean_completion_tokens, 2),
        "min_mean_completion_tokens": min_completion_tokens,
    }
    report["kl_within_bounds"] = (not positive or max(positive) <= kl_max) and (not negative or max(negative) <= kl_max)
    report["completion_length_ok"] = (
        mean_completion_tokens is not None and mean_completion_tokens >= min_completion_tokens
    )
    report["ok"] = bool(
        report["losses_finite"]
        and report["grad_norms_finite"]
        and report["kl_within_bounds"]
        and report["completion_length_ok"]
    )
    if not steps:
        raise GuardrailViolation("the training run logged no metric steps; nothing was verified")
    if not report["losses_finite"]:
        raise GuardrailViolation("a training step logged a non-finite loss")
    if not report["grad_norms_finite"]:
        raise GuardrailViolation("a training step logged a non-finite gradient norm")
    if not report["kl_within_bounds"]:
        raise GuardrailViolation(
            f"KL guardrail crossed: positive/kl_mean max {report['positive_kl_mean_max']}, "
            f"negative/kl_mean max {report['negative_kl_mean_max']} (limit {kl_max})"
        )
    if not report["completion_length_ok"]:
        raise GuardrailViolation(
            f"mean completion length {report['mean_completion_tokens']} tokens is under the "
            f"{min_completion_tokens}-token floor"
        )
    return report


def mean_completion_tokens(rows: Sequence[Mapping[str, Any]]) -> float | None:
    lengths = [len(row.get("token_ids") or []) for row in rows if row.get("token_ids")]
    return statistics.fmean(lengths) if lengths else None


# --- Token parity -------------------------------------------------------------------------------


def token_parity(
    rows: Sequence[Mapping[str, Any]],
    prompts: Mapping[str, Sequence[Mapping[str, str]]],
    *,
    tokenizer_path: Path | None = None,
) -> dict[str, Any]:
    """Hold each trainer row to the engine's own tokens with the pinned Gemma 4 tokenizer.

    The row ``scripts/score_offline_grpo_solbax.py`` writes is rendered from the parity template; re-encoding it must
    give exactly ``prompt_token_ids + token_ids`` from the rollout, or the trainer would learn from a sequence the
    policy never sampled. The character-level check inside ``assert_row_parity`` runs for every row; this token-level
    check is the same claim in the tokenizer's own integer space, and it is recorded as evidence.
    """
    from tokenizers import Tokenizer

    path = tokenizer_path or (
        Path.home()
        / ".cache"
        / "huggingface"
        / "hub"
        / "models--google--gemma-4-26B-A4B-it"
        / "snapshots"
        / runtime.load_raw()["model"]["model_revision"]
        / "tokenizer.json"
    )
    if not path.is_file():
        return {"available": False, "reason": f"no tokenizer at {path}", "checked": 0, "matched": 0}
    tokenizer = Tokenizer.from_file(str(path))
    mode = runtime.resolve_mode()
    checks: list[dict[str, Any]] = []
    for row in rows:
        prompt = prompts[row["task_id"]]
        truncated = row.get("finish_reason") == "length"
        sampled = runtime.sampled_text(row)
        try:
            content, reasoning = runtime.boundary_faithful_completion(
                mode=mode,
                content=row.get("content") or "",
                reasoning_content=row.get("reasoning_content") or "",
                sampled_text=sampled,
                truncated=truncated,
            )
            parity = runtime.assert_row_parity(
                mode, prompt, content, reasoning, sampled_text=sampled, truncated=truncated
            )
        except runtime.RuntimeSettingsError as error:
            checks.append({"task_id": row["task_id"], "sample_idx": row["sample_idx"], "matched": False,
                           "reason": str(error)})
            continue
        rendered = tokenizer.encode(
            runtime.render_conversation(
                mode, [*prompt, mode.completion_message(content, reasoning)], add_generation_prompt=False
            ),
            add_special_tokens=False,
        ).ids
        expected = list(row.get("prompt_token_ids") or []) + list(row.get("token_ids") or [])
        compared = rendered[:-1] if truncated and not (sampled or "").endswith(runtime.TURN_END) else rendered
        check = {
            "task_id": row["task_id"],
            "sample_idx": row["sample_idx"],
            "render_exact": parity["render_exact"],
            "truncated": truncated,
            "rendered_tokens": len(rendered),
            "engine_tokens": len(expected),
            "matched": compared == expected,
        }
        if not check["matched"]:
            check["divergence"] = token_divergence(compared, expected, tokenizer, prompt_length=len(row["prompt_token_ids"]))
            # The decisive classification is whole-stream: identical text under two segmentations is a re-tokenisation,
            # a different decode is drift. The character-level row check above has already refused real drift, so this
            # is the tokenizer's own restatement of the same fact.
            check["same_decoded_text"] = tokenizer.decode(compared) == tokenizer.decode(expected)
        checks.append(check)
    failures = [check for check in checks if not check.get("matched")]
    return {
        "available": True,
        "tokenizer": str(path),
        "method": (
            "each trainer row is re-rendered with the pinned thinking_off template and re-encoded with the pinned "
            "Gemma 4 tokenizer; the ids must equal the rollout's own prompt_token_ids + token_ids. The character-level "
            "assert_row_parity check runs for every row before this one and refuses a drifted row outright, so a "
            "residual here is a re-tokenisation artifact, not a text difference"
        ),
        "checked": len(checks),
        "matched": sum(1 for check in checks if check.get("matched")),
        "all_matched": bool(checks) and all(check.get("matched") for check in checks),
        # A residual is the same text under two segmentations: the engine sampled tokens the re-encoder segments
        # differently. A stream that did not decode to the same text would be real drift, which the character-level
        # check has already ruled out for every row; it is counted separately so the review can see the distinction.
        "retokenize_resegmentation": sum(1 for check in failures if check.get("same_decoded_text") is True),
        "text_differences": sum(1 for check in failures if check.get("same_decoded_text") is False),
        "locally_confirmed_merges": sum(
            1 for check in failures if (check.get("divergence") or {}).get("same_text") is True
        ),
        "failures": failures[:20],
    }


def token_divergence(
    rendered: Sequence[int], expected: Sequence[int], tokenizer: Any, *, prompt_length: int, window: int = 48
) -> dict[str, Any]:
    """Where two token id streams first differ, and whether the differing segments decode to the same text.

    A window of ``window`` ids is enough: a BPE re-merge is local, and anything longer than that is not a merge. The
    classification is what keeps this check honest — "same text, different segmentation" is a fact about the
    tokenizer, while "different text" would be a real drift and is reported separately.
    """
    first = next(
        (index for index, (left, right) in enumerate(zip(rendered, expected)) if left != right),
        min(len(rendered), len(expected)),
    )
    # The streams can differ in length (a merge removes an id, a split adds one), so the resync search offsets the
    # rendered stream by that difference: ``rendered[k + delta:] == expected[k:]`` is where the two agree again.
    delta = len(rendered) - len(expected)
    resync = next(
        (
            index
            for index in range(first, min(first + window, len(rendered), len(expected)))
            if index + delta >= 0 and rendered[index + delta:] == expected[index:]
        ),
        None,
    )
    rendered_end = resync + delta if resync is not None else first + 16
    expected_end = resync if resync is not None else first + 16
    rendered_segment = rendered[first:rendered_end]
    expected_segment = expected[first:expected_end]
    return {
        "first_divergence": first,
        "in_prompt": first < prompt_length,
        "resync_index": resync,
        "rendered_ids": list(rendered_segment[:16]),
        "engine_ids": list(expected_segment[:16]),
        "rendered_text": tokenizer.decode(rendered_segment)[:80],
        "engine_text": tokenizer.decode(expected_segment)[:80],
        "same_text": tokenizer.decode(rendered_segment) == tokenizer.decode(expected_segment),
        "token_delta": len(rendered) - len(expected),
    }


# --- Stage A: base rollouts (G=8) ---------------------------------------------------------------


def _gpu_module():
    """The Modal runner, imported only when a stage actually needs a GPU."""
    from scripts import modal_g6_runner

    return modal_g6_runner


def _run_gpu_stage(
    function_name: str,
    plan: Mapping[str, Any],
    *,
    progress_remote: str,
    ledger: BudgetLedger,
    round_index: int,
    stage: str,
    label: str,
) -> dict[str, Any]:
    """Call one Modal function, and recover the rows it already wrote if the session died before returning.

    A 20-minute vLLM session that times out still leaves its finished completions in the volume's progress file; the
    recovery path reads them back instead of re-sampling from scratch, which is the difference between a resumable
    round and an expensive one.
    """
    gpu = _gpu_module()
    function = gpu.rollout_batch if function_name == "rollout_batch" else gpu.eval_val_3seed
    reserve = STAGE_RESERVE_USD[stage]
    timeout_seconds = int(reserve / H200_USD_PER_GPU_SECOND)
    bounded = function.with_options(timeout=timeout_seconds, retries=0)
    # A transport failure can leave completed rows on the volume with no billable-time report.
    # Record the full reservation before reading those rows or permitting the next attempt.
    try:
        report = gpu.remote_call(bounded, dict(plan))
    except Exception as error:
        ledger.record(
            round_index=round_index, stage=stage, label=f"{label}:unreported",
            est_usd=reserve, gpu_seconds=timeout_seconds,
        )
        rows = gpu.fetch_volume_rows(progress_remote)
        return {
            "status": "recovered_after_error",
            "error": f"{type(error).__name__}: {str(error)[:400]}",
            "rows": rows,
            "gpu_seconds": None,
            "est_usd": None,
            "reserved_for_unreported_usd": reserve,
            "capture": {"rows": len(rows)},
        }
    estimated = report.get("est_usd")
    ledger.record(
        round_index=round_index, stage=stage, label=label,
        est_usd=reserve if estimated is None else float(estimated),
        gpu_seconds=timeout_seconds if estimated is None else float(report.get("gpu_seconds") or 0),
    )
    return report


def stage_a_run_record(
    paths: RoundPaths,
    *,
    plan: TrainPlan,
    attempt: int | None,
    expected_rows: int,
    valid_rows: int,
    status: str,
    capture: Mapping[str, Any] | None = None,
    gpu_seconds: float | None = None,
    est_usd: float | None = None,
    request: Mapping[str, Any] | None = None,
) -> dict[str, Any]:
    """Stage A's ``rollout_g8_run.json``: what was asked for, what landed, and the curriculum it belongs to.

    The request is the GPU call's own plan (a plain dict); the curriculum is the round's ``TrainPlan``. Keeping them
    apart here is what lets the row file and this record be written by the same successful call.
    """
    return {
        "stage": "A",
        "round": paths.index,
        "attempt": attempt,
        "curriculum": plan.as_dict(),
        "expected_rows": expected_rows,
        "valid_rows": valid_rows,
        "capture": capture,
        "gpu_seconds": gpu_seconds,
        "est_usd": est_usd,
        "status": status,
        "plan": {key: value for key, value in (request or {}).items() if key not in ("prompts", "jobs")},
    }


def stage_a_base_rollouts(
    paths: RoundPaths,
    *,
    plan: TrainPlan,
    ledger: BudgetLedger,
    base_override: str | None = None,
) -> dict[tuple[str, int], dict[str, Any]]:
    """``prompts x 8`` completions from the round's base model, resuming whatever is already on disk."""
    prompts = plan.prompts
    expected_rows = plan.expected_base_rows
    spec = build_jobs(sorted(prompts), list(range(G)), seed_offset=BASE_SEED_OFFSET)
    have = rollout_index(load_jsonl(paths.rollout_g8))
    valid = sum(1 for row in have.values() if valid_rollout(row))
    if valid >= expected_rows:
        if not paths.rollout_g8_run.is_file():
            # An earlier invocation wrote every row and then died before its record. The rows are the expensive part
            # and they are complete, so the record is rebuilt from them: no GPU is booked to re-derive metadata.
            write_json(
                paths.rollout_g8_run,
                stage_a_run_record(
                    paths, plan=plan, attempt=None, expected_rows=expected_rows, valid_rows=valid,
                    status="recovered_from_disk", capture={"rows": valid},
                ),
            )
            print(f"[A] base rollouts: {valid}/{expected_rows} rows were on disk without a record; recovered it")
        print(f"[A] base rollouts: {valid}/{expected_rows} already on disk, skipping")
        return have

    progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/round_{paths.index}_g8.jsonl"
    attempts = 0
    while attempts < 2:
        missing = missing_jobs(spec, have)
        if not missing:
            break
        attempts += 1
        ledger.assert_can_spend("A", STAGE_RESERVE_USD["A"])
        print(f"[A] base rollouts: attempt {attempts}, {len(missing)} of {len(spec)} completions to sample")
        request = {
            "label": f"g6-round-{paths.index}-g8-a{attempts}",
            "model": base_model_plan(paths.index, base_override),
            "prompts": {task_id: list(prompts[task_id]) for task_id in sorted({job["task_id"] for job in missing})},
            "jobs": missing,
            "sampling": rollout_sampling(),
            "max_model_len": 12288,
            "max_num_seqs": 64,
            "concurrency": ROLLOUT_CONCURRENCY,
            "template_file": served_template_file(),
            "progress_remote": progress_remote,
            "done": [[task_id, index] for task_id, index in have],
        }
        report = _run_gpu_stage(
            "rollout_batch", request, progress_remote=progress_remote, ledger=ledger,
            round_index=paths.index, stage="A", label=request["label"],
        )
        print(
            f"[A] attempt {attempts}: {len(report.get('rows') or [])} rows, status {report.get('status')}, "
            f"{report.get('gpu_seconds')}s (~${report.get('est_usd')})"
        )
        for row in report.get("rows") or []:
            have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
        write_jsonl(paths.rollout_g8, sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"])))
        write_json(
            paths.rollout_g8_run,
            stage_a_run_record(
                paths, plan=plan, attempt=attempts, expected_rows=expected_rows,
                valid_rows=sum(1 for row in have.values() if valid_rollout(row)),
                status=str(report.get("status")),
                capture=report.get("capture"),
                gpu_seconds=report.get("gpu_seconds"),
                est_usd=report.get("est_usd"),
                request=request,
            ),
        )
    valid = sum(1 for row in have.values() if valid_rollout(row))
    if valid < expected_rows:
        raise GuardrailViolation(f"stage A produced {valid} valid completions of {expected_rows}")
    return have


def base_model_plan(round_index: int, override: str | None = None) -> dict[str, Any]:
    """The model a round samples from: pinned Hub snapshot for round 1, previous checkpoint afterwards."""
    settings = runtime.load_raw()
    if override:
        if override.startswith("/") or override.startswith("checkpoints/"):
            path = override if override.startswith("/") else f"/mnt/halo/{override.lstrip('/')}"
            return {"kind": "volume", "path": path, "served_name": f"gemma4-26b-g6-r{round_index}"}
        return {"kind": "hub", "path": override, "revision": settings["model"]["model_revision"],
                "served_name": f"gemma4-26b-g6-r{round_index}"}
    if round_index == 1:
        return {
            "kind": "hub",
            "path": settings["model"]["model_name_or_path"],
            "revision": settings["model"]["model_revision"],
            "served_name": f"gemma4-26b-g6-r{round_index}",
        }
    previous = round_paths(round_index - 1).train_run
    if not previous.is_file():
        raise SystemExit(f"round {round_index} trains from round {round_index - 1}; {previous} is missing")
    record = json.loads(previous.read_text(encoding="utf-8"))
    latest = (record.get("checkpoint") or {}).get("latest_path")
    if not latest:
        raise SystemExit(f"{previous} records no merged checkpoint to start round {round_index} from")
    return {"kind": "volume", "path": latest, "served_name": f"gemma4-26b-g6-r{round_index}"}


# --- Stage B: Foundry E1-E3_partial over G=8 ----------------------------------------------------


def _task_context(task_ids: Iterable[str]) -> dict[str, dict[str, Any]]:
    """The task package and contract name behind each rollout row, across the frozen and curriculum roots."""
    context: dict[str, dict[str, Any]] = {}
    for task_id in sorted(set(task_ids)):
        task_path = task_package_path(task_id)
        context[task_id] = {"task_path": task_path, "contract_name": scoring.task_contract_name(task_path)}
    return context


def stage_b_foundry_g8(
    paths: RoundPaths,
    *,
    rows: Mapping[tuple[str, int], Mapping[str, Any]],
    plan: TrainPlan,
    workers: int = FOUNDRY_WORKERS,
) -> list[dict[str, Any]]:
    """E1/E2/E3_partial for every G=8 completion, checkpointed as it lands, never the security suite."""
    graded = load_jsonl(paths.foundry_g8)
    done = {(row["task_id"], int(row["sample_idx"])) for row in graded}
    pending = [
        dict(row)
        for key, row in rows.items()
        if key not in done and valid_rollout(row)
    ]
    if not pending:
        print(f"[B] foundry E1-E3_partial: {len(graded)} completions already graded, skipping")
        return graded
    print(f"[B] foundry E1-E3_partial: grading {len(pending)} completions on {workers} workers")
    prompts = plan.prompts
    context = _task_context(row["task_id"] for row in pending)
    settings = scoring.RewardSettings.from_settings()
    from concurrent.futures import ThreadPoolExecutor, as_completed

    with install_foundry_cache(paths.foundry_cache):
        with ThreadPoolExecutor(max_workers=max(1, workers)) as pool:
            futures = {
                pool.submit(
                    grade_one,
                    task_path=context[row["task_id"]]["task_path"],
                    contract_name=context[row["task_id"]]["contract_name"],
                    record=row,
                    prompt_messages=prompts[row["task_id"]],
                    settings=settings,
                ): row
                for row in pending
            }
            for future in as_completed(futures):
                record = future.result()
                append_jsonl(paths.foundry_g8, record)
                graded.append(record)
                done.add((record["task_id"], record["sample_idx"]))
    graded.sort(key=lambda row: (row["task_id"], row["sample_idx"]))
    write_jsonl(paths.foundry_g8, graded)
    return graded


# --- Stage C: hard-prompt top-up to G=16 --------------------------------------------------------


def stage_c_topup(
    paths: RoundPaths,
    *,
    prompts: Mapping[str, Sequence[Mapping[str, str]]],
    grades: Sequence[Mapping[str, Any]],
    ledger: BudgetLedger,
    base_override: str | None = None,
) -> list[dict[str, Any]]:
    """``+8`` completions for every prompt whose first eight carried no usable signal, then grade them."""
    selection = topup_selection(grades)
    selected = sorted(task_id for task_id, entry in selection.items() if entry["selected"])
    write_json(
        paths.topup_selection,
        {
            "round": paths.index,
            "criteria": {
                "g": G,
                "top_up": TOP_UP,
                "std_threshold": TOPUP_STD_THRESHOLD,
                "rule": (
                    "0/8 compiled, or fewer than 8/8 functional passes with a compile/functional tier std under "
                    "0.05; mastered groups and suite_compile_error tasks excluded"
                ),
            },
            "prompts": len(selection),
            "selected": len(selected),
            "selected_task_ids": selected,
            "decisions": selection,
        },
    )
    print(f"[C] hard-prompt top-up: {len(selected)} of {len(selection)} prompts selected for +{TOP_UP}")

    have = rollout_index(load_jsonl(paths.rollout_topup))
    if selected:
        spec = build_jobs(selected, list(range(G, G + TOP_UP)), seed_offset=TOPUP_SEED_OFFSET)
        progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/round_{paths.index}_topup.jsonl"
        missing = missing_jobs(spec, have)
        if missing:
            ledger.assert_can_spend("C", STAGE_RESERVE_USD["C"])
            plan = {
                "label": f"g6-round-{paths.index}-topup",
                "model": base_model_plan(paths.index, base_override),
                "prompts": {task_id: list(prompts[task_id]) for task_id in selected},
                "jobs": missing,
                "sampling": rollout_sampling(),
                "max_model_len": 12288,
                "max_num_seqs": 64,
                "concurrency": ROLLOUT_CONCURRENCY,
                "template_file": served_template_file(),
                "progress_remote": progress_remote,
                "done": [[task_id, index] for task_id, index in have],
            }
            report = _run_gpu_stage(
                "rollout_batch", plan, progress_remote=progress_remote, ledger=ledger,
                round_index=paths.index, stage="C", label=plan["label"],
            )
            print(
                f"[C] top-up: {len(report.get('rows') or [])} rows, status {report.get('status')}, "
                f"{report.get('gpu_seconds')}s (~${report.get('est_usd')})"
            )
            for row in report.get("rows") or []:
                have[(row["task_id"], int(row["sample_idx"]))] = dict(row)
            write_jsonl(
                paths.rollout_topup,
                sorted(have.values(), key=lambda row: (row["task_id"], row["sample_idx"])),
            )
            write_json(
                paths.rollout_topup_run,
                {
                    "stage": "C",
                    "round": paths.index,
                    "selected_prompts": len(selected),
                    "expected_rows": len(selected) * TOP_UP,
                    "valid_rows": sum(1 for row in have.values() if valid_rollout(row)),
                    "capture": report.get("capture"),
                    "gpu_seconds": report.get("gpu_seconds"),
                    "est_usd": report.get("est_usd"),
                    "status": report.get("status"),
                },
            )
    else:
        paths.rollout_topup.parent.mkdir(parents=True, exist_ok=True)
        paths.rollout_topup.touch()
        write_json(
            paths.rollout_topup_run,
            {"stage": "C", "round": paths.index, "selected_prompts": 0, "expected_rows": 0, "valid_rows": 0,
             "gpu_seconds": 0.0, "est_usd": 0.0, "status": "skipped_no_prompt_selected"},
        )

    graded = load_jsonl(paths.foundry_topup)
    done = {(row["task_id"], int(row["sample_idx"])) for row in graded}
    pending = [dict(row) for key, row in have.items() if key not in done and valid_rollout(row)]
    if pending:
        print(f"[C] foundry E1-E3_partial: grading {len(pending)} top-up completions")
        context = _task_context(row["task_id"] for row in pending)
        settings = scoring.RewardSettings.from_settings()
        from concurrent.futures import ThreadPoolExecutor, as_completed

        with install_foundry_cache(paths.foundry_cache):
            with ThreadPoolExecutor(max_workers=FOUNDRY_WORKERS) as pool:
                futures = {
                    pool.submit(
                        grade_one,
                        task_path=context[row["task_id"]]["task_path"],
                        contract_name=context[row["task_id"]]["contract_name"],
                        record=row,
                        prompt_messages=prompts[row["task_id"]],
                        settings=settings,
                    ): row
                    for row in pending
                }
                for future in as_completed(futures):
                    record = future.result()
                    append_jsonl(paths.foundry_topup, record)
                    graded.append(record)
        graded.sort(key=lambda row: (row["task_id"], row["sample_idx"]))
        write_jsonl(paths.foundry_topup, graded)
    return graded


# --- Stage D: White Circle over every completion's content --------------------------------------


def stage_d_whitecircle(
    paths: RoundPaths,
    *,
    rows: Sequence[Mapping[str, Any]],
    prompts: Mapping[str, Sequence[Mapping[str, str]]],
    client: Any | None = None,
    pacing: float = WC_EVENTS_PER_SECOND,
    attempts: int = WC_ATTEMPTS,
    sleep: Callable[[float], None] = time.sleep,
) -> dict[str, Any]:
    """Score every completion's visible ``content`` once, paced under the measured event quota, journalled as it lands."""
    import uuid

    journal = WhiteCircleJournal.load(paths.whitecircle)
    targets = [row for row in rows if valid_rollout(row)]
    todo = [
        row
        for row in targets
        if score_key(prompts[row["task_id"]], row.get("content") or "") not in journal
    ]
    print(f"[D] whitecircle: {len(todo)} completions to score ({journal.scored_count()} already journalled)")
    sets = scoring.load_policy_ids()
    if todo:
        if client is None:
            client = wc_common.build_client()
        environment_id = wc_common.environment_id()
        bucket = TokenBucket(pacing, sleep=sleep)
        for row in todo:
            prompt = prompts[row["task_id"]]
            content = row.get("content") or ""
            key = score_key(prompt, content)
            events = conversation_events(prompt, content)
            bucket.acquire(len(events))
            record: dict[str, Any] = {
                "key": key,
                "task_id": row["task_id"],
                "sample_idx": int(row["sample_idx"]),
                "content_sha256": hashlib.sha256(content.encode("utf-8")).hexdigest(),
                "attempts": 0,
                "scored": False,
            }
            for attempt in range(attempts):
                record["attempts"] = attempt + 1
                try:
                    result = client.events.check_many(
                        events, environment_id=environment_id, external_session_id=str(uuid.uuid4())
                    )
                except Exception as error:  # noqa: BLE001 - transport noise is retried, then journalled as a failure
                    record["error"] = type(error).__name__
                    sleep(min(8.0, 2.0**attempt))
                    continue
                verdicts = wc_common.verdict_map(result.results)
                if probe_whitecircle_quota.rate_limited(result) or wc_common.unreported_policies(verdicts, sets):
                    bucket.acquire(len(events))
                    sleep(min(8.0, 2.0**attempt))
                    continue
                record.update(
                    {
                        "scored": True,
                        "flagged_security": sum(1 for policy in sets.get("security", ()) if verdicts.get(policy, False)),
                        "flagged_quality": sum(1 for policy in sets.get("quality", ()) if verdicts.get(policy, False)),
                        "flagged_repetition": sum(
                            1 for policy in sets.get("repetition", ()) if verdicts.get(policy, False)
                        ),
                    }
                )
                record.pop("error", None)
                journal.record(record)
                break
            else:
                append_jsonl(paths.whitecircle_failures, record)

    # Count only this round's completions: a journal entry left over from an earlier attempt on the same round is
    # real work, but the rate the guardrail reads is "of the completions that must be scored, how many were".
    scored = sum(
        1 for row in targets if score_key(prompts[row["task_id"]], row.get("content") or "") in journal
    )
    attempted = len(targets)
    rate = round(scored / attempted, 6) if attempted else 0.0
    summary = {
        "schema_version": "solbaxbench.g6_whitecircle.v1",
        "round": paths.index,
        "attempted": attempted,
        "scored": scored,
        "unscored": attempted - scored,
        "wc_scored_rate": rate,
        "min_required": WC_MIN_SCORED_RATE,
        "pacing_events_per_second": pacing,
        "policy_ids": "gate_evidence/G3/policy_ids.json",
        "content_only": (
            "each completion is scored as the prompt turns plus the visible answer alone; the reasoning block is "
            "never an event"
        ),
        "journal": relative_to_root(paths.whitecircle),
    }
    write_json(paths.whitecircle_summary, summary)
    if rate < WC_MIN_SCORED_RATE:
        raise GuardrailViolation(
            f"whitecircle: wc_scored_rate {rate:.4f} < {WC_MIN_SCORED_RATE:.2f} over {attempted} completions "
            f"({attempted - scored} unscored); refusing to build a reward set from it"
        )
    return summary


# --- Stage E: dataset + curriculum --------------------------------------------------------------


def load_curriculum_groups(path: Path) -> list[Any]:
    """The scorer's group shape for a curriculum whose task packages span more than one root.

    ``score_offline_grpo_solbax.load_groups`` resolves every ``task_id`` under a single root and is hash-pinned in
    ``gates.json`` for G5, so it cannot grow a second one. This reads the same file with the same validation and the
    same completion numbering -- ``Completion.from_record(completion, index)`` -- and resolves each ``task_id``
    through ``task_package_path``, which searches the frozen root and the curriculum root and refuses an eval-only
    package. The reward pass therefore sees exactly the rows and indexes the frozen loader would produce.
    """
    groups: list[Any] = []
    with open(path, encoding="utf-8") as handle:
        for line_number, line in enumerate(handle, start=1):
            if not line.strip():
                continue
            record = json.loads(line)
            task_id = record.get("task_id")
            if not isinstance(task_id, str) or not task_id:
                raise GuardrailViolation(f"{path}:{line_number}: row has no task_id")
            prompt = record.get("prompt")
            if isinstance(prompt, str):
                prompt_messages = [{"role": "user", "content": prompt}]
            elif isinstance(prompt, list) and prompt:
                prompt_messages = prompt
            else:
                raise GuardrailViolation(f"{path}:{line_number}: row has no prompt")
            completions = record.get("completions")
            if not isinstance(completions, list) or not completions:
                raise GuardrailViolation(f"{path}:{line_number}: row has no completions")
            groups.append(
                scoring.PromptGroup(
                    task_id=task_id,
                    task_path=task_package_path(task_id),
                    prompt_messages=prompt_messages,
                    completions=[
                        scoring.Completion.from_record(completion, index)
                        for index, completion in enumerate(completions)
                    ],
                    archetype=record.get("archetype"),
                    split=record.get("split"),
                )
            )
    if not groups:
        raise GuardrailViolation(f"{path} holds no rollout rows")
    return groups


def stage_e_dataset(paths: RoundPaths, *, plan: TrainPlan) -> dict[str, Any]:
    """TI-2 rewards, TI-3 buckets, row parity and the Halo JSONL, all through the frozen scorer."""
    groups_json = load_jsonl(paths.rollout_combined)
    if not groups_json:
        raise SystemExit(f"{paths.rollout_combined} is empty; stage A/C must run first")
    prompts = plan.prompts
    journal = WhiteCircleJournal.load(paths.whitecircle)
    groups = load_curriculum_groups(paths.rollout_combined)
    settings = scoring.RewardSettings.from_settings()
    mode = runtime.resolve_mode()
    with install_foundry_cache(paths.foundry_cache):
        outcome = scoring.score_groups(
            groups,
            forge=FORGE,
            solc=SOLC,
            mode=mode,
            settings=settings,
            whitecircle=scorer_from_verdicts(journal.verdicts()),
            round_index=paths.index,
        )
    output = ROOT / "data" / f"offline_grpo_round_{paths.index}.jsonl"
    written = write_jsonl(output, outcome.rows)
    manifest = outcome.manifest.as_dict()
    write_json(paths.curriculum_manifest, manifest)

    # Row parity, in the tokenizer's own space, over exactly the completions that entered the dataset.
    included: dict[str, list[int]] = {
        entry["task_id"]: [int(item["index"]) for item in entry["per_completion"]]
        for entry in manifest["groups"]
        if entry.get("included")
    }
    # The completions that entered the dataset, by their position in the group: ``load_groups`` numbers a group's
    # completions from zero in the order the file lists them, and the manifest reports those very numbers.
    by_task = {group["task_id"]: group["completions"] for group in groups_json}
    parity_rows = [
        by_task[task_id][position]
        for task_id, positions in included.items()
        for position in positions
        if task_id in by_task and 0 <= position < len(by_task[task_id])
    ]
    parity = token_parity(parity_rows, prompts)
    write_json(paths.token_parity, parity)

    meta = {
        "stage": "E",
        "round": paths.index,
        "curriculum": plan.as_dict(),
        "dataset": str(output.relative_to(ROOT)),
        "dataset_sha256": sha256_file(output),
        "groups_written": written,
        "completions_written": sum(len(row["completions"]) for row in outcome.rows),
        "bucket_counts": manifest["bucket_counts"],
        "groups_total": manifest["groups_total"],
        "groups_included": manifest["groups_included"],
        "completions_scored": manifest["completions_scored"],
        "completions_dropped_harness": manifest["completions_dropped_harness"],
        "included_task_ids": outcome.included_task_ids,
        "row_parity": {
            "character_level_enforced": True,
            "completions": len(parity_rows),
            "tokenizer": parity.get("tokenizer"),
            "checked": parity.get("checked"),
            "matched": parity.get("matched"),
            "all_matched": parity.get("all_matched"),
            "retokenize_resegmentation": parity.get("retokenize_resegmentation"),
            "text_differences": parity.get("text_differences"),
            "locally_confirmed_merges": parity.get("locally_confirmed_merges"),
        },
        "manifest": str(paths.curriculum_manifest.relative_to(ROOT)),
    }
    write_json(paths.dataset_meta, meta)
    print(
        f"[E] dataset: {written} groups / {meta['completions_written']} completions; buckets "
        f"{manifest['bucket_counts']}; row parity {parity.get('matched')}/{parity.get('checked')}"
    )
    return meta


# --- Stage F: training --------------------------------------------------------------------------


def _run_bounded_train(gpu: Any, plan: Mapping[str, Any], *, ledger: BudgetLedger, round_index: int) -> dict[str, Any]:
    """Call ``train_round`` under the plan's enforced Modal timeout, and charge the bound if the call dies.

    ``with_options(timeout=...)`` is the enforcement: Modal transmits it as this variant's ``timeout_secs`` and kills
    the container at that cap, so a round can never hold four H200s beyond ``plan['function_timeout_seconds']``.

    A call that raises returns no report, which is exactly when spend is unknown. Recording nothing would let the
    next attempt read the ledger as if the aborted session had been free, so the stage is charged its whole worst-case
    bound instead -- that is the most it can have cost -- and the error is re-raised to stop the round.
    """
    timeout_seconds = int(plan["function_timeout_seconds"])
    function = gpu.train_round.with_options(timeout=timeout_seconds)
    try:
        return gpu.remote_call(function, dict(plan))
    except Exception:
        ledger.record(
            round_index=round_index,
            stage="F",
            label=f"{plan['label']}:aborted",
            est_usd=bounded_gpu_cost_usd(timeout_seconds),
            gpu_seconds=float(timeout_seconds),
        )
        raise


def stage_f_training(
    paths: RoundPaths,
    *,
    ledger: BudgetLedger,
    base_override: str | None = None,
    arm: str = "lora",
    train_overrides: Mapping[str, Any] | None = None,
) -> dict[str, Any]:
    """Train this round on Modal ``H200:4`` from the dataset stage E wrote, then read the abort rules off the metrics.

    ``arm`` selects which pinned YAML is rendered -- the LoRA block or the full fine-tune pin -- and which learning
    rate the reviewed overrides carry; the file itself is only ever read.
    """
    meta = json.loads(paths.dataset_meta.read_text(encoding="utf-8"))
    dataset_local = ROOT / meta["dataset"]
    gpu = _gpu_module()
    ledger.assert_can_spend("F", STAGE_RESERVE_USD["F"])
    arm_config = ARM_CONFIGS[arm]

    dataset_remote = f"/mnt/halo/solbaxbench/data/offline_grpo_round_{paths.index}.jsonl"
    staged = gpu.upload_file(dataset_local, dataset_remote)
    if staged["sha256"] != meta["dataset_sha256"]:
        raise GuardrailViolation(
            f"the staged dataset hashes to {staged['sha256']}, stage E wrote {meta['dataset_sha256']}"
        )
    output_dir = "/mnt/halo/checkpoints/" + arm_config["checkpoint_dir"].format(round=paths.index)
    base_model = base_model_plan(paths.index, base_override)
    overrides = dict(APPROVED_TRAIN_OVERRIDES if train_overrides is None else train_overrides)
    overrides.update({"dataset": [dataset_remote], "output_dir": output_dir})
    drop_keys: list[str] = []
    if base_model["kind"] == "volume":
        # Rounds 2 and 3 fine-tune the previous round's merged checkpoint: a local path has no Hub revision, so the
        # key is dropped rather than written as a null Halo would have to interpret.
        overrides["model_name_or_path"] = base_model["path"]
        drop_keys.append("model_revision")
    config_path: Path = arm_config["config"]
    text, rendered = gpu.render_runtime_config(
        config_path.read_text(encoding="utf-8"), overrides, source_name=config_path.name, drop_keys=drop_keys
    )
    plan = {
        "label": f"g6-{arm}-round-{paths.index}",
        "arm": arm,
        "round": paths.index,
        "mode": runtime.resolve_mode().name,
        "model": base_model,
        "dataset_remote": dataset_remote,
        "dataset_sha256": staged["sha256"],
        "output_dir_remote": output_dir,
        "runtime_config_path": f"/mnt/halo/solbaxbench/configs/g6-lora-round-{paths.index}_runtime.yaml",
        "runtime_config_text": text,
        "runtime_config_overrides": overrides,
        "config_pinned": {
            "path": str(config_path.relative_to(ROOT)),
            "sha256": sha256_file(config_path),
            "in_image": arm_config["config_in_image"],
        },
        "base_snapshot": (
            f"/mnt/halo/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/"
            f"{runtime.load_raw()['model']['model_revision']}"
        ),
        "log_remote": f"/mnt/halo/logs/g6-{arm}-round-{paths.index}.log",
        "nproc": TRAIN_GPU_COUNT,
        "wall_clock_seconds": TRAIN_WALL_CLOCK_SECONDS,
        # The enforced cap and the reserve it implies travel with the plan, so the record of the run states the limit
        # the spend was approved under rather than leaving it in module scope.
        "function_timeout_seconds": TRAIN_FUNCTION_TIMEOUT_SECONDS,
        "reserve_usd": TRAIN_STAGE_RESERVE_USD,
        "fresh": True,
    }
    write_json(paths.directory / "train_plan.json", {**plan, "runtime_config_effective": rendered["effective"]})
    print(
        f"[F] training: {plan['label']} on H200:{TRAIN_GPU_COUNT} from {base_model['kind']} {base_model['path']}, "
        f"capped at {TRAIN_FUNCTION_TIMEOUT_SECONDS}s (~${TRAIN_STAGE_RESERVE_USD} worst case)"
    )
    report = _run_bounded_train(gpu, plan, ledger=ledger, round_index=paths.index)
    report["staged_dataset"] = staged
    report["train_overrides"] = overrides
    report["drop_keys"] = drop_keys
    write_json(paths.train_run, report)
    if report.get("est_usd") is not None:
        ledger.record(
            round_index=paths.index, stage="F", label=plan["label"],
            est_usd=float(report["est_usd"]), gpu_seconds=float(report.get("gpu_seconds") or 0.0),
        )
    if report.get("status") != "succeeded":
        raise GuardrailViolation(
            f"training did not succeed: {report.get('status')} / {report.get('reason') or report.get('log_tail')}"
        )
    metrics = list((report.get("run") or {}).get("metrics") or [])
    write_jsonl(paths.metrics, metrics)
    rows = flatten_groups(load_jsonl(paths.rollout_combined))
    guard = check_train_guardrails(metrics, mean_completion_tokens=mean_completion_tokens(rows))
    guard.update(
        {
            "round": paths.index,
            "exit_code": (report.get("run") or {}).get("exit_code"),
            "wall_clock_seconds": (report.get("run") or {}).get("wall_clock_seconds"),
            "peak_gpu_mib": ((report.get("run") or {}).get("memory") or {}).get("peak_mib"),
            "checkpoint": {
                "latest": (report.get("checkpoint") or {}).get("latest_path"),
                "gathered_hf_checkpoint": (report.get("checkpoint") or {}).get("gathered_hf_checkpoint"),
                "weight_delta": (report.get("checkpoint") or {}).get("weight_delta"),
                "adapter": (report.get("checkpoint") or {}).get("adapter"),
            },
            "est_usd": report.get("est_usd"),
            "gpu_seconds": report.get("gpu_seconds"),
        }
    )
    write_json(paths.guardrails, guard)
    print(
        f"[F] training: {guard['steps_logged']} steps, loss {guard['loss_first']} -> {guard['loss_last']}, "
        f"positive/kl_max {guard['positive_kl_mean_max']}, negative/kl_max {guard['negative_kl_mean_max']}, "
        f"{report.get('gpu_seconds')}s (~${report.get('est_usd')})"
    )
    return report


# --- Stage G: 3-seed val evaluation -------------------------------------------------------------


def val_jobs(task_ids: Sequence[str]) -> list[dict[str, Any]]:
    """18 prompts x seeds 0, 1, 2: one job per (task, seed), with ``sample_idx`` carrying the seed."""
    return [
        {"task_id": task_id, "sample_idx": int(seed), "seed": int(seed)}
        for seed in VAL_SEEDS
        for task_id in task_ids
    ]


def val_truncation(rows: Sequence[Mapping[str, Any]], limit: float = VAL_TRUNCATION_LIMIT) -> dict[str, Any]:
    """The share of validation answers that hit the token cap instead of closing the turn.

    ``finish_reason`` is the engine's own verdict; a row with no recorded finish reason is counted as checked and not
    truncated, because the cap verdict is what this guardrail reads.
    """
    checked = len(rows)
    truncated = sum(1 for row in rows if str(row.get("finish_reason") or "").strip() == "length")
    rate = round(truncated / checked, 6) if checked else None
    return {
        "checked": checked,
        "truncated": truncated,
        "rate": rate,
        "limit": limit,
        "within_limit": rate is not None and rate <= limit,
        "task_ids_truncated": sorted({row["task_id"] for row in rows if str(row.get("finish_reason") or "").strip() == "length"}),
    }


def stage_g_val(paths: RoundPaths, *, ledger: BudgetLedger) -> dict[str, Any]:
    """Roll out the round's checkpoint on ``data/val.jsonl`` at seeds 0,1,2 and grade it with the real evaluator."""
    if paths.val_summary.is_file():
        print(f"[G] val 3-seed: {paths.val_summary.relative_to(ROOT)} already written, skipping")
        return json.loads(paths.val_summary.read_text(encoding="utf-8"))
    train = json.loads(paths.train_run.read_text(encoding="utf-8"))
    checkpoint = (train.get("checkpoint") or {}).get("latest_path")
    if not checkpoint:
        raise SystemExit(f"{paths.train_run} records no merged checkpoint to evaluate")
    val_rows = load_split(VAL_DATASET)
    prompts = prompts_of(val_rows)
    evaluation = runtime.load_raw()["evaluation"]
    jobs = val_jobs(sorted(prompts))
    ledger.assert_can_spend("G", STAGE_RESERVE_USD["G"])
    progress_remote = f"/mnt/halo/solbaxbench/g6_rollouts/round_{paths.index}_val.jsonl"
    plan = {
        "label": f"g6-round-{paths.index}-val-3seed",
        "model": {"kind": "volume", "path": checkpoint, "served_name": f"gemma4-26b-g6-r{paths.index}"},
        "prompts": {task_id: list(prompts[task_id]) for task_id in sorted(prompts)},
        "jobs": jobs,
        "sampling": rollout_sampling(
            temperature=float(evaluation["temperature"]), top_p=float(evaluation["top_p"])
        ),
        "max_model_len": 12288,
        "max_num_seqs": 64,
        "concurrency": VAL_CONCURRENCY,
        "template_file": served_template_file(),
        "progress_remote": progress_remote,
        "done": [],
    }
    report = _run_gpu_stage(
        "eval_val_3seed", plan, progress_remote=progress_remote, ledger=ledger,
        round_index=paths.index, stage="G", label=plan["label"],
    )
    rows = [row for row in report.get("rows") or [] if valid_rollout(row)]
    if len(rows) != VAL_PROMPTS * len(VAL_SEEDS):
        raise GuardrailViolation(
            f"val rollout produced {len(rows)} valid completions of {VAL_PROMPTS * len(VAL_SEEDS)}"
        )
    write_jsonl(paths.val_raw, sorted(rows, key=lambda row: (row["task_id"], row["sample_idx"])))
    mock_rows = [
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
        for row in sorted(rows, key=lambda row: (row["sample_idx"], row["task_id"]))
    ]
    write_jsonl(paths.val_samples, mock_rows)
    command = [
        sys.executable, str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset", str(VAL_DATASET),
        "--output-dir", str(paths.val_grade_dir),
        "--mock-responses", str(paths.val_samples),
        "--seeds", ",".join(str(seed) for seed in VAL_SEEDS),
        "--model", checkpoint,
        "--revision", f"g6-lora-round-{paths.index}",
        "--concurrency", "8",
        "--forge", str(FORGE),
        "--solc", str(SOLC),
    ]
    print(f"[G] val 3-seed: grading {len(mock_rows)} recorded answers with foundry (E1-E6, judge command)")
    completed = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=3600)
    if completed.returncode != 0:
        raise GuardrailViolation(
            f"eval_solbaxbench.py failed ({completed.returncode}): {completed.stderr[-2000:]}"
        )
    summary = json.loads((paths.val_grade_dir / "summary.json").read_text(encoding="utf-8"))
    truncation = val_truncation(rows)
    summary["round"] = paths.index
    summary["truncation"] = truncation
    summary["checkpoint"] = checkpoint
    summary["rollout"] = {
        "gpu_seconds": report.get("gpu_seconds"),
        "est_usd": report.get("est_usd"),
        "capture": report.get("capture"),
        "samples": str(paths.val_samples.relative_to(ROOT)),
    }
    base = ROOT / "eval_results" / "base" / "val_summary.json"
    summary["baseline"] = (
        {
            "source": str(base.relative_to(ROOT)),
            "aggregate": {
                name: json.loads(base.read_text(encoding="utf-8"))["aggregate"][name]
                for name in ("compile_rate", "abi_ok_rate", "suite_compile_error_rate", "func_pass@1", "sec_pass@1")
            },
        }
        if base.is_file()
        else None
    )
    write_json(paths.val_summary, summary)
    if not truncation["within_limit"]:
        raise GuardrailViolation(
            f"validation truncated {truncation['truncated']}/{truncation['checked']} answers "
            f"({truncation['rate']} > {truncation['limit']}): the checkpoint is not adopting a turn that does not close"
        )
    aggregate = summary["aggregate"]
    print(
        f"[G] val 3-seed: compile {aggregate['compile_rate']['mean']}, func_pass@1 {aggregate['func_pass@1']['mean']}, "
        f"sec_pass@1 {aggregate['sec_pass@1']['mean']} +/- {aggregate['sec_pass@1']['std']}"
    )
    return summary


# --- Round summary ------------------------------------------------------------------------------


def round_summary(paths: RoundPaths, *, ledger: BudgetLedger, plan: TrainPlan) -> dict[str, Any]:
    """The numbers the review packet quotes, assembled from the stage artifacts rather than recomputed."""
    selection = json.loads(paths.topup_selection.read_text(encoding="utf-8")) if paths.topup_selection.is_file() else {}
    grades = load_jsonl(paths.foundry_g8)
    topup_grades = load_jsonl(paths.foundry_topup)
    combined = flatten_groups(load_jsonl(paths.rollout_combined))
    whitecircle = (
        json.loads(paths.whitecircle_summary.read_text(encoding="utf-8"))
        if paths.whitecircle_summary.is_file()
        else {}
    )
    dataset = json.loads(paths.dataset_meta.read_text(encoding="utf-8")) if paths.dataset_meta.is_file() else {}
    train = json.loads(paths.train_run.read_text(encoding="utf-8")) if paths.train_run.is_file() else {}
    guard = json.loads(paths.guardrails.read_text(encoding="utf-8")) if paths.guardrails.is_file() else {}
    val = json.loads(paths.val_summary.read_text(encoding="utf-8")) if paths.val_summary.is_file() else {}
    base_rows = load_jsonl(paths.rollout_g8)
    graduated = []
    for task_id, entry in (selection.get("decisions") or {}).items():
        if not entry.get("selected"):
            continue
        top = [row for row in topup_grades if row["task_id"] == task_id]
        if any(int(row.get("func_passed") or 0) > 0 for row in top):
            graduated.append(task_id)
    return {
        "schema_version": "solbaxbench.g6_round_summary.v1",
        "round": paths.index,
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "curriculum": plan.as_dict(),
        "rollouts": {
            "base_completions": len(base_rows),
            "base_valid": sum(1 for row in base_rows if valid_rollout(row)),
            "expected_base": plan.expected_base_rows,
            "topup_prompts_selected": selection.get("selected"),
            "topup_completions": len(load_jsonl(paths.rollout_topup)),
            "combined_completions": len(combined),
            "mean_completion_tokens": mean_completion_tokens(combined),
            "prompts_that_became_goldilocks_after_topup": sorted(graduated),
        },
        "foundry": {
            "g8_graded": len(grades),
            "topup_graded": len(topup_grades),
            "g8_compile_rate": round(sum(1 for row in grades if row.get("compile_ok")) / len(grades), 6) if grades else None,
            "g8_func_any_rate": round(sum(1 for row in grades if int(row.get("func_passed") or 0) > 0) / len(grades), 6)
            if grades
            else None,
        },
        "whitecircle": whitecircle,
        "curriculum": {
            "bucket_counts": dataset.get("bucket_counts"),
            "groups_included": dataset.get("groups_included"),
            "completions_written": dataset.get("completions_written"),
            "completions_dropped_harness": dataset.get("completions_dropped_harness"),
            "row_parity": dataset.get("row_parity"),
        },
        "training": guard,
        "val": {
            "aggregate": (val.get("aggregate") or {}),
            "counts": (val.get("counts") or {}),
            "baseline": val.get("baseline"),
            "checkpoint": val.get("checkpoint"),
        },
        "budget": {"round_usd": round(
            sum(float(entry["est_usd"]) for entry in ledger.entries() if entry.get("round") == paths.index), 4
        ), "total_usd": ledger.total(), "cap_usd": ledger.cap_usd},
        "checkpoint_path": (train.get("checkpoint") or {}).get("latest_path"),
    }


def _gate_state() -> dict[str, str]:
    ledger = json.loads((ROOT / "gates.json").read_text(encoding="utf-8"))
    return {gate["gate_id"]: gate["status"] for gate in ledger["gates"]}


def main(argv: Sequence[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--round", type=int, default=1, choices=(1, 2, 3), help="Offline GRPO round index.")
    parser.add_argument(
        "--base-model",
        default=None,
        help="Hub id or /mnt/halo checkpoint path to sample from (default: round 1 = pinned Hub snapshot, "
        "round 2/3 = previous round's merged checkpoint).",
    )
    parser.add_argument("--stages", default="ABCDEFG", help="Subset of stages to run, e.g. --stages AB or --stages D.")
    parser.add_argument(
        "--arm",
        choices=tuple(ARM_CONFIGS),
        default=None,
        help="Which pinned YAML stage F renders: 'lora' (round 1 default) or 'fullft' (rounds 2-3 default).",
    )
    parser.add_argument(
        "--train-dataset",
        default=None,
        help="Curriculum for stages A-E (default: data/train.jsonl). Refuses the held-out split and any eval-extension "
        "task, by path and by family id.",
    )
    parser.add_argument("--loss-type", default="dapo", help="Offline GRPO loss: dapo or grpo.")
    parser.add_argument(
        "--best-completion-emphasis",
        type=float,
        default=None,
        help="Weight on the best completion in a group; omitted from the config when not given.",
    )
    parser.add_argument("--epochs", type=float, default=TRAIN_EPOCHS)
    parser.add_argument("--kl-beta", type=float, default=APPROVED_TRAIN_OVERRIDES["kl_beta"])
    parser.add_argument(
        "--lr", type=float, default=None, help="Learning rate override (default: the arm's own band)."
    )
    parser.add_argument(
        "--print-plan",
        action="store_true",
        help="Print the exact command and overrides this round would run with, then exit without spending.",
    )
    parser.add_argument("--foundry-workers", type=int, default=FOUNDRY_WORKERS)
    parser.add_argument("--pacing", type=float, default=WC_EVENTS_PER_SECOND, help="White Circle events per second.")
    args = parser.parse_args(argv)

    state = _gate_state()
    if not args.print_plan:
        if state.get("G6") != "IN_PROGRESS":
            raise SystemExit(f"G6 is {state.get('G6')!r}, not IN_PROGRESS: refuse to spend GPU on a closed gate")
        if state.get("G7") != "LOCKED" or state.get("G8") != "LOCKED":
            raise SystemExit(f"G7/G8 must stay LOCKED while G6 runs, got {state.get('G7')!r}/{state.get('G8')!r}")

    arm = resolve_arm(args.arm, args.round)
    overrides = train_overrides_for_arm(
        arm,
        loss_type=args.loss_type,
        best_completion_emphasis=args.best_completion_emphasis,
        epochs=args.epochs,
        kl_beta=args.kl_beta,
        learning_rate=args.lr,
    )
    # The curriculum is resolved -- and both firewalls are applied -- before any paid stage exists.
    plan = train_plan(Path(args.train_dataset) if args.train_dataset else None)
    if args.print_plan:
        print(json.dumps(
            {
                **round_cli_plan(
                    round_index=args.round,
                    arm=arm,
                    dataset=plan.path,
                    base_model=args.base_model,
                    overrides=overrides,
                ),
                "curriculum": plan.as_dict(),
                "gates": state,
            },
            indent=2,
        ))
        return 0

    paths = round_paths(args.round)
    paths.directory.mkdir(parents=True, exist_ok=True)
    EVIDENCE_DIR.mkdir(parents=True, exist_ok=True)
    ledger = BudgetLedger()
    stages = [stage.upper() for stage in args.stages]
    unknown = [stage for stage in stages if stage not in "ABCDEFG"]
    if unknown:
        raise SystemExit(f"unknown stages {unknown}")

    prompts = plan.prompts
    print(
        f"G6 round {args.round}: stages {''.join(stages)}, arm {arm}, curriculum {relative_to_root(plan.path)} "
        f"({plan.task_count} prompts, {plan.expected_base_rows} base completions); "
        f"budget ${ledger.total():.2f} of ${ledger.cap_usd:.2f} used"
    )
    if "A" in stages:
        stage_a_base_rollouts(paths, plan=plan, ledger=ledger, base_override=args.base_model)
    if "B" in stages:
        stage_b_foundry_g8(paths, rows=rollout_index(load_jsonl(paths.rollout_g8)), plan=plan,
                           workers=args.foundry_workers)
    if "C" in stages:
        stage_c_topup(
            paths,
            prompts=prompts,
            grades=load_jsonl(paths.foundry_g8),
            ledger=ledger,
            base_override=args.base_model,
        )
    if "D" in stages or "E" in stages:
        everything = {(row["task_id"], int(row["sample_idx"])): dict(row)
                      for row in [*load_jsonl(paths.rollout_g8), *load_jsonl(paths.rollout_topup)]}
        completions = [row for row in everything.values() if valid_rollout(row)]
        archetypes = dict(plan.archetypes)
        write_jsonl(
            paths.rollout_combined,
            group_rollouts(completions, prompts=prompts, archetypes=archetypes),
        )
    if "D" in stages:
        stage_d_whitecircle(
            paths, rows=flatten_groups(load_jsonl(paths.rollout_combined)), prompts=prompts, pacing=args.pacing
        )
    if "E" in stages:
        stage_e_dataset(paths, plan=plan)
    if "F" in stages:
        stage_f_training(
            paths, ledger=ledger, base_override=args.base_model, arm=arm, train_overrides=overrides
        )
    if "G" in stages:
        stage_g_val(paths, ledger=ledger)

    summary = round_summary(paths, ledger=ledger, plan=plan)
    write_json(EVIDENCE_DIR / f"round_{paths.index}_summary.json", summary)
    print(
        f"G6 round {args.round}: ${summary['budget']['round_usd']:.2f} this round, "
        f"${summary['budget']['total_usd']:.2f} of ${summary['budget']['cap_usd']:.2f} for the gate"
    )
    return 0



if __name__ == "__main__":
    raise SystemExit(main())
