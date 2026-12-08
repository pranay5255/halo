"""SolBaxBench's Halo Offline GRPO runner on Modal: the G5 smokes (both arms) and G6's iterative rounds.

One module, two containers, no resident service. ``train_offline_grpo`` runs
``scripts/training/grpo/offline.py`` under ``torchrun`` on ``H200:4``, commits its checkpoint to Modal Volume v2
``halo-runs`` and exits; ``verify_checkpoint_vllm`` serves a checkpoint (or the base snapshot) with ``vllm serve`` on
one ``H200``, answers a fixed probe set, terminates vLLM and exits. Nothing is billed after the last row is written.

Two training arms, one entrypoint each: ``run_smoke`` renders the pinned full-fine-tune YAML, ``run_lora_smoke``
renders ``configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml`` (attention PEFT + native grouped expert
LoRA). Both write ``/mnt/halo/checkpoints/<label>`` and ``eval_results/g5_smoke/<label>_train_run.json``, so one
comparison reads two runs that differ only in the config. ``run_verify_arms`` serves base, full fine-tune and LoRA at
the frozen evaluation settings for the G5 decision.

Layout on the volume (v2, committed after every write):

- ``/mnt/halo/solbaxbench/data/<dataset>.jsonl``: the scorer's Offline GRPO JSONL, uploaded by the entrypoint;
- ``/mnt/halo/solbaxbench/configs/<label>_runtime.yaml``: the effective Halo config, rendered on the host from the
  pinned YAML plus this module's overrides, so the run's config is auditable before a GPU second is spent;
- ``/mnt/halo/checkpoints/<label>``: the checkpoint tree, cleanly separated per label (G5 never writes a G6 dir).

Two rules the container enforces on itself:

1. **A hard wall clock.** ``TRAIN_WALL_CLOCK_SECONDS`` kills ``torchrun`` (its whole process group) and returns a
   partial report, so a hung step cannot bill the 35-minute function timeout out. ``we ran out of time`` is data.
2. **The weights moved.** Before returning, it compares at least two language-model tensors between the cached
   ``google/gemma-4-26B-A4B-it`` snapshot and the saved checkpoint and refuses a zero delta: a checkpoint that
   reloads but holds the base weights is the one failure a clean exit code would hide.

The training knobs live in the runtime YAML rather than on the command line, so the effective config is one file
that is hashed, recorded and re-readable; ``configs/runtime_settings.json`` stays the single source of truth for the
model pin, the mode and the sequence budgets.
"""

from __future__ import annotations

import ast
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
from typing import Any, Mapping, Sequence

import modal

REPO_ROOT = Path(__file__).resolve().parents[1]
RUNTIME_SETTINGS_PATH = REPO_ROOT / "configs" / "runtime_settings.json"
RUNTIME_SETTINGS_REMOTE = "/opt/runtime_settings.json"
PINNED_CONFIG_PATH = REPO_ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml"
LORA_CONFIG_PATH = REPO_ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"
TEMPLATE_PATH = REPO_ROOT / "configs" / "templates" / "gemma4-nothink-offline.jinja"
PILOT_DIR = REPO_ROOT / "eval_results" / "g4_pilot"
SMOKE_DIR = REPO_ROOT / "eval_results" / "g5_smoke"
SMOKE_DATASET_PATH = REPO_ROOT / "data" / "offline_grpo_smoke.jsonl"
VAL_DATASET_PATH = REPO_ROOT / "data" / "val.jsonl"

MODEL_ID = "google/gemma-4-26B-A4B-it"
MODEL_REVISION = "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
REMOTE_DATA_ROOT = f"{VOLUME_PATH}/solbaxbench"
REMOTE_CONFIG_ROOT = f"{REMOTE_DATA_ROOT}/configs"
REMOTE_CONFIG_PINNED = "/opt/solbaxbench/offline-grpo-nothink.yaml"
REMOTE_CONFIG_LORA = "/opt/solbaxbench/offline-grpo-nothink-lora.yaml"
REMOTE_TEMPLATE = "/workspace/jinja-templates/gemma4/gemma4-nothink-offline.jinja"
SERVED_TEMPLATE = "/opt/templates/gemma4-nothink-offline.jinja"
TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:hopper-1.3.0"
VLLM_IMAGE = "public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0"
H200_USD_PER_GPU_SECOND = 0.001386
SMOKE_LABEL = "g5-smoke-nothink"
LORA_LABEL = "g5-smoke-nothink-lora"
SMOKE_STEPS = 10
SMOKE_GRAD_ACCUM = 2
SMOKE_WARMUP_STEPS = 2
TRAIN_WALL_CLOCK_SECONDS = 32 * 60
TRAIN_FUNCTION_TIMEOUT = 35 * 60
# 23 prompts on one H200 (the LoRA arm answers the five train probes and all 18 val tasks) do not fit the
# 15-minute window the five-probe run used: one completion at the 6144-token cap alone took 37.6 s there.
VERIFY_FUNCTION_TIMEOUT = 40 * 60
SERVER_STARTUP_BUDGET_SECONDS = 12 * 60
PROBE_COUNT = 5
PROBE_CONCURRENCY = 4
PROBE_TEMPERATURE = 0.6
PROBE_TOP_P = 0.95
PROBE_SEED = 0
PROBE_MAX_TOKENS = 6144
PROBE_MAX_MODEL_LEN = 12288
G5_GPU_BUDGET_USD = 12.0

_SECRETS = (re.compile(r"hf_[A-Za-z0-9]{20,}"), re.compile(r"(?i)(authorization:\s*bearer\s*)\S+"))

# ``configs/modal_train_solbaxbench.py`` is uploaded whole into the container, where ``REPO_ROOT`` resolves to ``/``
# and no checkout file exists. Nothing below this line may read a host file at import time: the container imports this
# module to find its function, and a host path here is a startup crash on a paid GPU worker.


def runtime_settings() -> dict[str, Any]:
    """The pinned runtime settings on the host, or the copy the image carries when nothing else is readable."""
    for path in (RUNTIME_SETTINGS_PATH, Path(RUNTIME_SETTINGS_REMOTE)):
        if path.is_file():
            return json.loads(path.read_text(encoding="utf-8"))
    raise RuntimeError(
        f"no runtime settings at {RUNTIME_SETTINGS_PATH} or {RUNTIME_SETTINGS_REMOTE}; the host renders the config"
    )


def locked_mode_name() -> str:
    return runtime_settings()["default_mode"]


def locked_mode() -> dict[str, Any]:
    settings = runtime_settings()
    return settings["modes"][settings["default_mode"]]

app = modal.App("solbaxbench-offline-grpo")

training_image = (
    modal.Image.from_registry(TRAINING_IMAGE)
    .entrypoint([])
    .run_commands("pip install --upgrade 'typing_extensions>=4.14' 'aiohttp>=3.12' 'whitehalo==1.3.0'")
    .env(
        {
            "PYTHONPATH": "/workspace",
            "HALO_IN_CONTAINER": "1",
            "CUDA_DEVICE_MAX_CONNECTIONS": "1",
            "PYTORCH_CUDA_ALLOC_CONF": "expandable_segments:True",
            "HF_HOME": f"{VOLUME_PATH}/hf",
            "HF_HUB_CACHE": f"{VOLUME_PATH}/hf/hub",
            "HF_DATASETS_CACHE": f"{VOLUME_PATH}/hf/datasets",
            "TMPDIR": f"{VOLUME_PATH}/tmp",
            "HALO_DATA_ROOT": VOLUME_PATH,
        }
    )
    .add_local_file(str(TEMPLATE_PATH), REMOTE_TEMPLATE)
    .add_local_file(str(PINNED_CONFIG_PATH), REMOTE_CONFIG_PINNED)
    .add_local_file(str(LORA_CONFIG_PATH), REMOTE_CONFIG_LORA)
)

vllm_image = (
    modal.Image.from_registry(VLLM_IMAGE)
    .entrypoint([])
    .run_commands(
        "ln -sf /usr/bin/python3 /usr/local/bin/python3",
        "ln -sf /usr/bin/python3 /usr/local/bin/python",
        f"python3 -m pip install --no-cache-dir 'modal=={modal.__version__}'",
    )
    .env({"VLLM_SERVER_DEV_MODE": "0"})
    .add_local_file(str(TEMPLATE_PATH), SERVED_TEMPLATE)
)

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")
# A batched v2 upload writes into a directory that exists; it silently drops a file whose parent does not. Staging
# therefore creates the parents in a container first, which is a few CPU-seconds and no GPU at all.
staging_image = modal.Image.debian_slim()


# --- Config rendering (host side, no GPU) -------------------------------------------------------


def smoke_overrides(
    *,
    dataset_remote: str,
    output_dir_remote: str,
    steps: int = SMOKE_STEPS,
    grad_accum: int = SMOKE_GRAD_ACCUM,
    kl_beta: float | None = None,
) -> dict[str, Any]:
    """The smoke's knobs over the pinned ``thinking_off`` YAML.

    Every one lands on a key the pinned file already declares or on a ``TrainingArguments`` field the CPU audit
    accepts (``gate_evidence/G4/offline_grpo_config_cpu_check.json``). ``test_size`` is 0.06 rather than the pinned
    0.05 because Halo requires a proportion strictly inside ``(0, 1)`` and the smoke file holds 17 rows: 0.05 can
    round to an empty eval split at this size, while 0.06 always leaves at least one eval group and 15 train groups
    (15 optimizer steps of 8 rows per epoch), so a 10-step run never runs out of data and never repeats a group.

    ``grad_accum`` is 2 for the smoke so 4 GPUs x 2 x 1 = 8 rows per step is one group of eight on the 17-group
    file, exactly as Option 1 ran: the pinned 8 belongs to G6's 32 completions per step and would make a 10-step
    smoke a 2.5-step run over the same data. ``kl_beta`` is passed only where the run pins it on the command line
    as well, so the LoRA smoke's 0.05 is visible in the rendered config instead of implicit in the pinned file.
    """
    overrides: dict[str, Any] = {
        "dataset": [dataset_remote],
        "output_dir": output_dir_remote,
        "max_steps": steps,
        "save_strategy": "steps",
        "save_steps": steps,
        "gradient_accumulation_steps": grad_accum,
        "num_train_epochs": 2.0,
        "test_size": 0.06,
        "warmup_steps": SMOKE_WARMUP_STEPS,
        "logging_steps": 1,
    }
    if kl_beta is not None:
        overrides["kl_beta"] = kl_beta
    return overrides


def runtime_config(
    pinned_text: str, overrides: Mapping[str, Any], *, source_name: str | None = None
) -> tuple[str, dict[str, Any]]:
    """Render the effective Halo YAML: the pinned file with this run's overrides applied.

    Returns ``(yaml_text, effective_dict)``. ``yaml`` is imported here rather than at module scope so the host
    wiring stays importable without it; the container always has it, because Halo reads YAML.
    """
    import yaml

    effective = yaml.safe_load(pinned_text) or {}
    pinned = dict(effective)
    effective.update({key: value for key, value in overrides.items()})
    header = (
        "# Rendered by configs/modal_train_solbaxbench.py from "
        f"{source_name or PINNED_CONFIG_PATH.name} (sha256 of the pinned file is recorded beside this run).\n"
        "# Every key here is either declared by the pinned file or accepted by Halo's OfflineGRPOConfig /\n"
        "# TrainingArguments (gate_evidence/G4/offline_grpo_config_cpu_check.json, 0 unknown keys).\n"
    )
    text = header + yaml.safe_dump(effective, sort_keys=True, default_flow_style=False)
    return text, {"pinned": pinned, "effective": effective, "overrides": dict(overrides)}


# --- In-container helpers -----------------------------------------------------------------------


def _redact(text: str) -> str:
    for pattern in _SECRETS:
        text = pattern.sub("<redacted>", text)
    return text


def _load_metric_line(line: str) -> dict[str, Any] | None:
    """Parse one trainer log line into a metric record, or ``None`` when it is not one.

    transformers logs a dict per log step; the text form varies with its logging configuration, so all three
    encodings are tried and a line that is not a dict of numbers is dropped rather than guessed at.
    """
    text = line.strip()
    if not (text.startswith("{") and text.endswith("}")):
        return None
    for parse in (json.loads, ast.literal_eval):
        try:
            candidate = parse(text)
        except (ValueError, SyntaxError):
            continue
        if not isinstance(candidate, dict) or not ("loss" in candidate or "grad_norm" in candidate):
            # The final ``train_runtime`` summary carries ``train_loss`` and would otherwise count as a step.
            continue
        record: dict[str, Any] = {}
        for key, value in candidate.items():
            if isinstance(value, str):
                try:
                    record[str(key)] = float(value)
                    continue
                except ValueError:
                    record[str(key)] = value
                    continue
            record[str(key)] = value
        return record
    return None


class _MemorySampler(threading.Thread):
    """Peak per-device GPU memory while the trainer runs, sampled off ``nvidia-smi``.

    ``Thread`` calls an internal ``_stop`` hook out of ``join`` and ``_wait_for_tstate_lock``, so neither the halt
    event nor the join helper may take that name: shadowing it raises on the way out of a finished training run.
    """

    def __init__(self, interval: float = 5.0) -> None:
        super().__init__(daemon=True)
        self.interval = interval
        self.peak_mib: list[int] = []
        self.total_mib: list[int] = []
        self._halt = threading.Event()

    def run(self) -> None:
        while not self._halt.is_set():
            try:
                output = subprocess.run(
                    ["nvidia-smi", "--query-gpu=memory.used,memory.total", "--format=csv,noheader,nounits"],
                    capture_output=True, text=True, timeout=20,
                ).stdout
            except (OSError, subprocess.SubprocessError):  # pragma: no cover - no driver in the polling window
                output = ""
            for index, line in enumerate(output.splitlines()):
                used, _, total = line.partition(",")
                try:
                    used_mib, total_mib = int(used.strip()), int(total.strip())
                except ValueError:
                    continue
                while len(self.peak_mib) <= index:
                    self.peak_mib.append(0)
                    self.total_mib.append(total_mib)
                self.peak_mib[index] = max(self.peak_mib[index], used_mib)
            self._halt.wait(self.interval)

    def finish(self) -> dict[str, Any]:
        self._halt.set()
        self.join(timeout=30)
        peak = max(self.peak_mib) if self.peak_mib else None
        total = max(self.total_mib) if self.total_mib else None
        return {
            "per_device_peak_mib": self.peak_mib,
            "per_device_total_mib": self.total_mib,
            "peak_mib": peak,
            "peak_fraction": round(peak / total, 4) if peak and total else None,
        }


def _terminate_group(process: subprocess.Popen) -> None:
    """Kill the whole ``torchrun`` process group: the workers must not outlive the wall clock."""
    try:
        os.killpg(os.getpgid(process.pid), 15)
    except (ProcessLookupError, PermissionError):  # pragma: no cover - already gone
        return
    try:
        process.wait(timeout=120)
    except subprocess.TimeoutExpired:  # pragma: no cover - a wedged worker
        try:
            os.killpg(os.getpgid(process.pid), 9)
        except (ProcessLookupError, PermissionError):
            pass
        process.wait(timeout=60)


def _run_trainer(
    command: Sequence[str], *, deadline_seconds: float, log_path: Path
) -> dict[str, Any]:
    """Run ``torchrun`` under a hard wall clock, streaming every line through the metric parser."""
    started = time.monotonic()
    lines: list[str] = []
    steps: list[dict[str, Any]] = []
    process = subprocess.Popen(
        list(command), cwd="/workspace", stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, encoding="utf-8", errors="replace", bufsize=1, start_new_session=True,
    )
    sampler = _MemorySampler()
    sampler.start()

    def reader() -> None:
        assert process.stdout is not None
        for raw in process.stdout:
            line = raw.rstrip("\n")
            lines.append(line)
            print(line, flush=True)
            metric = _load_metric_line(line)
            if metric is not None:
                steps.append({"seconds": round(time.monotonic() - started, 2), **metric})

    thread = threading.Thread(target=reader, daemon=True)
    thread.start()
    timed_out = False
    while process.poll() is None:
        if time.monotonic() - started > deadline_seconds:
            timed_out = True
            _terminate_group(process)
            break
        time.sleep(2)
    thread.join(timeout=120)
    memory = sampler.finish()
    elapsed = round(time.monotonic() - started, 1)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    return {
        "exit_code": process.returncode,
        "timed_out": timed_out,
        "wall_clock_seconds": elapsed,
        "log_path": str(log_path),
        "log_lines": len(lines),
        "log_tail": _redact("\n".join(lines[-40:])),
        "metrics": steps,
        "memory": memory,
    }


def _index_of(path: Path) -> dict[str, Any] | None:
    index = path / "model.safetensors.index.json"
    if not index.is_file():
        return None
    return json.loads(index.read_text(encoding="utf-8"))


def _weight_map(path: Path) -> tuple[dict[str, str], dict[str, Any] | None]:
    """``{tensor: shard}`` for a checkpoint directory, indexed or single-file, plus its index metadata."""
    index = _index_of(path)
    if index is not None:
        return dict(index["weight_map"]), index.get("metadata")
    single = path / "model.safetensors"
    if not single.is_file():
        return {}, None
    from safetensors import safe_open

    with safe_open(str(single), framework="pt") as handle:
        return {name: single.name for name in handle.keys()}, None


def _base_key(name: str, weight_map: Mapping[str, str]) -> str | None:
    """The base snapshot's name for a checkpoint tensor, tolerating the multimodal wrapper's prefix."""
    if name in weight_map:
        return name
    for swapped in (name.replace("language_model.", ""), f"model.language_model.{name[len('model.'):]}"):
        if swapped != name and swapped in weight_map:
            return swapped
    suffix = name.split(".")
    for candidate in weight_map:
        tail = candidate.split(".")
        if len(tail) >= len(suffix) and tail[-len(suffix):] == suffix:
            return candidate
    return None


def _pick_delta_tensors(weight_map: Mapping[str, str], base_map: Mapping[str, str]) -> list[str]:
    """One attention tensor and one expert tensor of the first decoder layers.

    Both adapter halves have to be proved moved: an attention-projection delta for the stock-PEFT half and an
    expert delta for the native grouped half. A full fine-tune moves both too, so the same pair serves both arms and
    the comparison reads the same two tensors.
    """
    keys = sorted(weight_map)
    chosen: list[str] = []
    for needle in (".layers.0.self_attn.q_proj", ".layers.0.experts.down_proj", ".layers.1.experts.down_proj"):
        for name in keys:
            if needle in name and _base_key(name, base_map) is not None and name not in chosen:
                chosen.append(name)
                break
        if len(chosen) >= 2:
            break
    return chosen[:2]


def _adapter_report(checkpoint: Path) -> dict[str, Any] | None:
    """The unmerged adapter a ``merge_expert_lora_on_save`` checkpoint keeps in ``resume_adapter/``.

    ``save_peft_adapters`` writes the attention half as ordinary PEFT tensors and the expert half as grouped
    ``.experts.<attr>.lora_{A,B}`` tensors beside them, so the sum of the adapter files' elements is exactly the
    trainable parameter count of a mixed LoRA run. The merged weights at the checkpoint root cannot answer that:
    they hold every frozen base tensor too.
    """
    adapter = checkpoint / "resume_adapter"
    if not adapter.is_dir():
        return None
    config_path = adapter / "adapter_config.json"
    config: dict[str, Any] = {}
    if config_path.is_file():
        config = json.loads(config_path.read_text(encoding="utf-8"))
    # A PEFT save writes ``adapter_model.safetensors`` (not the ``model.safetensors`` the base layout uses), so the
    # shards are globbed rather than read through ``_weight_map``.
    shards = sorted(adapter.glob("*.safetensors"))
    if not shards:
        return {
            "path": str(adapter),
            "peft_type": config.get("peft_type"),
            "config": config,
            "tensors": 0,
            "trainable_parameters": None,
            "reason": "no safetensors adapter file in resume_adapter/",
        }
    from safetensors import safe_open

    by_half = {"attention": 0, "expert": 0}
    tensors = 0
    trainable = 0
    for shard in shards:
        with safe_open(str(shard), framework="pt") as handle:
            for name in handle.keys():
                elements = math.prod(handle.get_slice(name).get_shape())
                tensors += 1
                trainable += elements
                by_half["expert" if ".experts." in name else "attention"] += elements
    return {
        "path": str(adapter),
        "peft_type": config.get("peft_type"),
        "marker": (checkpoint / "resume_adapter.json").is_file(),
        "config": config,
        "tensors": tensors,
        "trainable_parameters": trainable,
        "trainable_by_half": by_half,
    }


def _delta_norm(checkpoint: Path, base: Path, names: Sequence[str], base_map: Mapping[str, str]) -> list[dict[str, Any]]:
    """``||checkpoint - base||`` and the relative delta for each tensor, in bf16-to-float32 chunks."""
    from safetensors import safe_open

    ckpt_files, _ = _weight_map(checkpoint)
    base_files = base_map
    if not ckpt_files:
        raise RuntimeError(f"{checkpoint} carries no safetensors shards")
    results: list[dict[str, Any]] = []
    for name in names:
        base_name = _base_key(name, base_files)
        if base_name is None:
            results.append({"tensor": name, "compared": False, "reason": "no base tensor with this name"})
            continue
        with safe_open(str(checkpoint / ckpt_files[name]), framework="pt") as handle:
            trained = handle.get_tensor(name)
        with safe_open(str(base / base_files[base_name]), framework="pt") as handle:
            original = handle.get_tensor(base_name)
        if trained.shape != original.shape:
            results.append(
                {"tensor": name, "compared": False, "reason": f"shape {tuple(trained.shape)} vs {tuple(original.shape)}"}
            )
            continue
        flat_trained, flat_original = trained.reshape(-1), original.reshape(-1)
        chunk = 1 << 24
        squared_delta = squared_base = 0.0
        maximum = 0.0
        for start in range(0, flat_trained.numel(), chunk):
            piece = flat_trained[start:start + chunk].float()
            reference = flat_original[start:start + chunk].float()
            difference = piece - reference
            squared_delta += float(difference.pow(2).sum())
            squared_base += float(reference.pow(2).sum())
            maximum = max(maximum, float(difference.abs().max()))
        delta = math.sqrt(squared_delta)
        norm = math.sqrt(squared_base)
        results.append(
            {
                "tensor": name,
                "base_tensor": base_name,
                "compared": True,
                "elements": int(flat_trained.numel()),
                "dtype": str(trained.dtype),
                "delta_norm": round(delta, 6),
                "base_norm": round(norm, 6),
                "relative_delta": round(delta / norm, 8) if norm else None,
                "max_abs_delta": round(maximum, 8),
                "changed": delta > 0.0,
            }
        )
        del trained, original, flat_trained, flat_original
    return results


def _checkpoint_report(output_dir: Path, label: str) -> dict[str, Any]:
    """What was saved, whether it is a gathered HF checkpoint, and whether its weights moved."""
    checkpoints = sorted(
        (path for path in output_dir.glob("checkpoint-*") if path.is_dir()),
        key=lambda path: int(path.name.split("-")[-1]),
    )
    report: dict[str, Any] = {
        "output_dir": str(output_dir),
        "label": label,
        "checkpoints": [path.name for path in checkpoints],
    }
    if not checkpoints:
        report["latest"] = None
        return report
    latest = checkpoints[-1]
    files = sorted(path.name for path in latest.iterdir() if path.is_file())
    weight_map, index_metadata = _weight_map(latest)
    report.update(
        {
            "latest": latest.name,
            "latest_step": int(latest.name.split("-")[-1]),
            "files": files,
            "has_config": (latest / "config.json").is_file(),
            "safetensors": [name for name in files if name.endswith(".safetensors")],
            "has_index": _index_of(latest) is not None,
            "tensor_count": len(weight_map) or None,
            "total_size_bytes": (index_metadata or {}).get("total_size"),
            "gathered_hf_checkpoint": bool(
                (latest / "config.json").is_file()
                and weight_map
                and any(name.endswith(".safetensors") for name in files)
            ),
        }
    )
    base = Path(f"{VOLUME_PATH}/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/{MODEL_REVISION}")
    adapter = _adapter_report(latest)
    report["adapter"] = adapter
    # The merged checkpoint is the 26B model at bf16 plus the config and tokenizer files, so half its total_size is
    # its parameter count to within the small non-bf16 leaves; the trainable share is quoted against that estimate.
    base_parameters = int(report.get("total_size_bytes") or 0) // 2
    if adapter and adapter.get("trainable_parameters") and base_parameters:
        report["adapter"]["base_parameters_estimate"] = base_parameters
        report["adapter"]["trainable_fraction"] = round(adapter["trainable_parameters"] / base_parameters, 8)
    base_map, _ = _weight_map(base)
    if not weight_map or not base_map:
        report["weight_delta"] = {"compared": False, "reason": "no safetensors map on the checkpoint or the base cache"}
        return report
    names = _pick_delta_tensors(weight_map, base_map)
    deltas = _delta_norm(latest, base, names, base_map)
    report["weight_delta"] = {
        "base_snapshot": str(base),
        "base_revision": MODEL_REVISION,
        "tensors": deltas,
        "compared": bool(deltas) and all(entry.get("compared") for entry in deltas),
        "weights_updated": bool(deltas) and all(entry.get("changed") for entry in deltas),
    }
    return report


# --- Modal functions ----------------------------------------------------------------------------


@app.function(image=staging_image, volumes={VOLUME_PATH: volume}, timeout=5 * 60)
def ensure_volume_dirs(paths: list[str]) -> list[str]:
    """Create volume directories (and commit), so a following batched upload has a parent to write into."""
    created: list[str] = []
    for path in paths:
        target = Path(VOLUME_PATH) / path.strip("/")
        target.mkdir(parents=True, exist_ok=True)
        created.append(str(target))
    volume.commit()
    return created


@app.function(
    image=training_image,
    gpu="H200:4",
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT,
    cpu=16,
)
def train_offline_grpo(plan: dict) -> dict:
    """One Offline GRPO run: render the config, launch ``torchrun``, audit the checkpoint, commit, exit."""
    started = time.monotonic()
    for subdir in ("hf", "hf/datasets", "tmp", "checkpoints", "solbaxbench/data", "solbaxbench/configs"):
        (Path(VOLUME_PATH) / subdir).mkdir(parents=True, exist_ok=True)

    runtime_path = Path(plan["runtime_config_path"])
    runtime_path.parent.mkdir(parents=True, exist_ok=True)
    runtime_path.write_text(plan["runtime_config_text"], encoding="utf-8")
    dataset_remote = Path(plan["dataset_remote"])
    if not dataset_remote.is_file():
        return {"status": "failed", "reason": f"dataset {dataset_remote} was not staged on the volume"}
    dataset_sha256 = hashlib.sha256(dataset_remote.read_bytes()).hexdigest()
    if dataset_sha256 != plan["dataset_sha256"]:
        return {
            "status": "failed",
            "reason": (
                f"staged dataset {dataset_remote} hashes to {dataset_sha256}, the host staged "
                f"{plan['dataset_sha256']}: a stale round would train on the wrong groups"
            ),
        }
    template = Path(REMOTE_TEMPLATE)
    if not template.is_file():
        return {"status": "failed", "reason": f"chat template {template} is not in the image"}

    output_dir = Path(plan["output_dir_remote"])
    if plan.get("fresh") and output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    dataset_rows = [
        json.loads(line) for line in dataset_remote.read_text(encoding="utf-8").splitlines() if line.strip()
    ]
    report: dict[str, Any] = {
        "status": "running",
        "label": plan["label"],
        "started_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gpu": "H200:4",
        "image": TRAINING_IMAGE,
        "model": {"hf_id": MODEL_ID, "revision": MODEL_REVISION},
        "mode": plan["mode"],
        "config_pinned": plan.get("config_pinned"),
        "dataset": {
            "remote": str(dataset_remote),
            "sha256": dataset_sha256,
            "rows": len(dataset_rows),
            "completions": sum(len(row.get("completions", [])) for row in dataset_rows),
        },
        "runtime_config": {
            "path": str(runtime_path),
            "sha256": hashlib.sha256(runtime_path.read_bytes()).hexdigest(),
            "overrides": plan["runtime_config_overrides"],
            "text": plan["runtime_config_text"],
        },
        "output_dir": str(output_dir),
    }

    command = [
        "torchrun", f"--nproc_per_node={plan['nproc']}", "/workspace/scripts/training/grpo/offline.py",
        str(runtime_path),
    ]
    report["command"] = " ".join(command)
    run = _run_trainer(
        command, deadline_seconds=float(plan["wall_clock_seconds"]),
        log_path=Path(plan["log_remote"]),
    )
    report["run"] = {key: value for key, value in run.items() if key != "log_tail"}
    report["log_tail"] = run["log_tail"]
    report["checkpoint"] = _checkpoint_report(output_dir, plan["label"])
    report["status"] = "succeeded" if run["exit_code"] == 0 and not run["timed_out"] else "failed"
    if report["status"] == "succeeded" and not report["checkpoint"].get("gathered_hf_checkpoint"):
        report["status"] = "failed"
        report["reason"] = "no gathered HF checkpoint was saved"
    volume.commit()
    report["gpu_seconds"] = round(time.monotonic() - started, 1)
    report["est_usd"] = round(report["gpu_seconds"] * 4 * H200_USD_PER_GPU_SECOND, 4)
    volume.commit()
    return report


@app.function(
    image=vllm_image,
    gpu="H200",
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=VERIFY_FUNCTION_TIMEOUT,
    cpu=8,
)
def verify_checkpoint_vllm(plan: dict) -> dict:
    """Serve one trained checkpoint, answer the probe set, stop vLLM, return the rows and the spend."""
    started = time.monotonic()
    checkpoint = Path(plan["checkpoint_remote"])
    report: dict[str, Any] = {
        "checkpoint": str(checkpoint),
        "served_model_name": plan["served_model_name"],
        "arm": plan.get("arm"),
        "probe_set": plan.get("probe_set"),
        "steps": {},
        "rows": [],
    }
    if not (checkpoint / "config.json").is_file():
        report["status"] = "failed"
        report["reason"] = f"{checkpoint} carries no config.json; nothing to serve"
        report["gpu_seconds"] = round(time.monotonic() - started, 1)
        report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
        return report
    if not Path(SERVED_TEMPLATE).is_file():
        report["status"] = "failed"
        report["reason"] = f"served template {SERVED_TEMPLATE} is not in the image"
        report["gpu_seconds"] = round(time.monotonic() - started, 1)
        report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
        return report

    command = [
        "vllm", "serve", str(checkpoint),
        "--served-model-name", plan["served_model_name"],
        "--port", "8000",
        "--dtype", "bfloat16",
        "--max-model-len", str(plan["max_model_len"]),
        "--chat-template", SERVED_TEMPLATE,
        "--reasoning-parser", "gemma4",
        "--moe-backend", "triton",
        "--enable-prefix-caching",
        "--gpu-memory-utilization", "0.9",
        "--max-num-seqs", str(max(8, len(plan["prompts"]))),
    ]
    log_path = Path("/tmp/vllm-ckpt.log")
    process = subprocess.Popen(
        command, stdout=log_path.open("wb"), stderr=subprocess.STDOUT, start_new_session=True
    )
    ready_at = None
    while time.monotonic() - started < SERVER_STARTUP_BUDGET_SECONDS:
        if process.poll() is not None:
            break
        if _health():
            ready_at = time.monotonic()
            break
        time.sleep(5)
    report["steps"]["server"] = {
        "command": " ".join(command[3:]),
        "ready": ready_at is not None,
        "startup_seconds": round((ready_at or time.monotonic()) - started, 1),
        "template": SERVED_TEMPLATE,
    }
    if ready_at is None:
        report["status"] = "failed"
        report["log_tail"] = _redact("\n".join(log_path.read_text(errors="replace").splitlines()[-60:]))
        _terminate_group(process)
        report["gpu_seconds"] = round(time.monotonic() - started, 1)
        report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
        return report

    served = _get("/v1/models") or {}
    report["steps"]["server"]["max_model_len"] = next(
        (entry.get("max_model_len") for entry in served.get("data", [])), None
    )

    generation_started = time.monotonic()

    def answer(job: tuple[int, dict]) -> tuple[int, dict]:
        """One probe: post it, and return its row with the plan's order restored by the caller."""
        index, probe = job
        body = {
            "model": plan["served_model_name"],
            "messages": probe["prompt"],
            "max_tokens": plan["max_tokens"],
            "chat_template_kwargs": {"enable_thinking": bool(plan["enable_thinking"])},
            "temperature": plan["temperature"],
            "top_p": plan["top_p"],
            "seed": plan["seed"],
            "logprobs": True,
            "top_logprobs": 0,
            "return_token_ids": True,
        }
        begun = time.monotonic()
        payload = _post("/v1/chat/completions", body, timeout=1800)
        elapsed = round(time.monotonic() - begun, 1)
        if "choices" not in payload:
            return index, {"task_id": probe["task_id"], "error": payload, "seconds": elapsed}
        choice = payload["choices"][0]
        message = choice.get("message") or {}
        entries = ((choice.get("logprobs") or {}).get("content") or [])
        return index, {
            "task_id": probe["task_id"],
            "stratum": probe["stratum"],
            "seed": plan["seed"],
            "content": message.get("content") or "",
            "reasoning_content": message.get("reasoning_content") or message.get("reasoning") or "",
            "finish_reason": choice.get("finish_reason"),
            "prompt_token_ids": payload.get("prompt_token_ids") or choice.get("prompt_token_ids"),
            "token_ids": choice.get("token_ids"),
            "tokens": [entry.get("token", "") for entry in entries if isinstance(entry, dict)],
            "usage": payload.get("usage"),
            "seconds": elapsed,
            "request": {key: value for key, value in body.items() if key != "messages"},
        }

    # The five-probe run answered sequentially in 75 s; 23 prompts that way would not fit a function timeout, and a
    # 6144-token completion alone costs ~38 s. vLLM batches the concurrent requests, so the wall clock follows total
    # tokens rather than the request count.
    concurrency = int(plan.get("concurrency") or PROBE_CONCURRENCY)
    with ThreadPoolExecutor(max_workers=concurrency) as pool:
        answered = list(pool.map(answer, list(enumerate(plan["prompts"]))))
    report["rows"] = [row for _, row in sorted(answered, key=lambda pair: pair[0])]
    report["steps"]["generation"] = {
        "seconds": round(time.monotonic() - generation_started, 1),
        "requests": len(plan["prompts"]),
        "concurrency": concurrency,
    }
    _terminate_group(process)
    report["status"] = "completed"
    report["log_tail"] = _redact("\n".join(log_path.read_text(errors="replace").splitlines()[-10:]))
    report["gpu_seconds"] = round(time.monotonic() - started, 1)
    report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
    return report


@app.function(
    image=training_image,
    volumes={VOLUME_PATH: volume},
    timeout=10 * 60,
    cpu=4,
)
def report_checkpoint_adapter(checkpoint_remote: str) -> dict:
    """Read one saved checkpoint's adapter on CPU (no GPU): what trained, and how much of the base it is.

    The training run records the same block, but a run whose adapter file was written after the report—or under a
    name the reader did not expect—needs a second, cheap look at the checkpoint itself. Nothing here touches weights
    of the base: only the adapter shards' tensor metadata is read.
    """
    checkpoint = Path(checkpoint_remote)
    report: dict[str, Any] = {"checkpoint": str(checkpoint), "started_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())}
    report["adapter"] = _adapter_report(checkpoint)
    index = _index_of(checkpoint)
    total_size = ((index or {}).get("metadata") or {}).get("total_size")
    report["total_size_bytes"] = total_size
    report["resume_adapter_marker"] = (checkpoint / "resume_adapter.json").is_file()
    report["root_files"] = sorted(path.name for path in checkpoint.iterdir() if path.is_file()) if checkpoint.is_dir() else []
    adapter = report["adapter"] or {}
    base_parameters = int(total_size or 0) // 2
    if adapter.get("trainable_parameters") and base_parameters:
        adapter["base_parameters_estimate"] = base_parameters
        adapter["trainable_fraction"] = round(adapter["trainable_parameters"] / base_parameters, 8)
    return report


def _get(path: str, timeout: float = 5.0) -> dict | None:
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:8000{path}", timeout=timeout) as response:
            if path == "/health":
                return {"ok": response.status == 200}
            return json.loads(response.read().decode())
    except (urllib.error.URLError, OSError, TimeoutError, ValueError):
        return None


def _health() -> bool:
    try:
        with urllib.request.urlopen("http://127.0.0.1:8000/health", timeout=5) as response:
            return response.status == 200
    except (urllib.error.URLError, OSError, TimeoutError, ValueError):
        return False


def _post(path: str, body: dict, *, timeout: float) -> dict:
    request = urllib.request.Request(
        f"http://127.0.0.1:8000{path}", data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"}, method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode())
    except urllib.error.HTTPError as error:
        return {"http_error": error.code, "body": _redact(error.read().decode(errors="replace")[:600])}


# --- Host entrypoints ---------------------------------------------------------------------------


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def upload_dataset(local: Path, remote: str) -> dict[str, Any]:
    """Stage the Offline GRPO JSONL on the volume: create its directory, then one batched v2 upload."""
    if not local.is_file():
        raise SystemExit(f"{local} does not exist; build it with scripts/build_g5_smoke_dataset.py")
    parent = str(Path(remote).parent)
    created = ensure_volume_dirs.remote([parent])
    with volume.batch_upload(force=True) as batch:
        batch.put_file(str(local), remote)
    return {
        "local": str(local),
        "remote": remote,
        "bytes": local.stat().st_size,
        "sha256": hashlib.sha256(local.read_bytes()).hexdigest(),
        "directories": created,
    }


def _probe_entry(
    tasks: Sequence[Mapping[str, Any]], stats: Mapping[str, Mapping[str, Any]], task_id: str, stratum: str
) -> dict[str, Any]:
    """One probe row: the frozen prompt plus the base arm's own record on it, for the side-by-side review."""
    task = next(entry for entry in tasks if entry["task_id"] == task_id)
    task_stats = stats.get(task_id, {})
    return {
        "task_id": task_id,
        "stratum": stratum,
        "archetype": task.get("archetype"),
        "prompt": task["prompt"],
        "base_reward_mean": task_stats.get("reward_mean"),
        "base_sec_pass_of_8": task_stats.get("sec_pass"),
        "base_func_pass_of_8": task_stats.get("func_pass"),
        "base_compile_ok_of_8": task_stats.get("compile_ok"),
    }


def select_probe_prompts(count: int = PROBE_COUNT) -> list[dict[str, Any]]:
    """Stratified probe set over the pilot: mastered, security-broken, functional-only, compile-only, compiler-hit.

    The five completions of the base model on these prompts are the comparison the review reads, so each stratum
    is a different failure mode of the base: every completion secure, compiles but violates a property, func-tests
    partially, compiles only, and a task whose own suites hit ``suite_compile_error``.
    """
    graded = {
        (record["task_id"], int(record["index"])): record
        for record in (
            json.loads(line)
            for line in (PILOT_DIR / "graded_thinking_off.jsonl").read_text(encoding="utf-8").splitlines()
            if line.strip()
        )
    }
    rewards = {
        (record["task_id"], int(record["index"])): record
        for record in (
            json.loads(line)
            for line in (PILOT_DIR / "reward_thinking_off.jsonl").read_text(encoding="utf-8").splitlines()
            if line.strip()
        )
    }
    tasks = [
        json.loads(line)
        for line in (PILOT_DIR / "pilot_tasks_24.jsonl").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    strata: dict[str, list[str]] = {
        "mastered": [],
        "security_broken": [],
        "functional_partial": [],
        "compile_only": [],
        "suite_compile_error": [],
    }
    stats: dict[str, dict[str, Any]] = {}
    for task in tasks:
        task_id = task["task_id"]
        keys = [(task_id, index) for index in range(8) if (task_id, index) in graded]
        if len(keys) != 8:
            continue
        compiles = sum(1 for key in keys if graded[key].get("compile_ok"))
        functions = sum(1 for key in keys if graded[key].get("func_pass"))
        secure = sum(1 for key in keys if graded[key].get("sec_pass"))
        audit = sum(1 for key in keys if graded[key].get("suite_compile_error"))
        stats[task_id] = {
            "compile_ok": compiles,
            "func_pass": functions,
            "sec_pass": secure,
            "suite_compile_error": audit,
            "reward_mean": round(sum(rewards[key]["reward"] for key in keys if key in rewards) / len(keys), 6)
            if all(key in rewards for key in keys)
            else None,
        }
        if audit:
            strata["suite_compile_error"].append(task_id)
        elif secure == len(keys) and functions == len(keys):
            strata["mastered"].append(task_id)
        elif compiles == len(keys) and functions == len(keys) and secure == 0:
            strata["security_broken"].append(task_id)
        elif compiles == len(keys) and secure == 0:
            strata["functional_partial"].append(task_id)
        elif 0 < compiles < len(keys):
            strata["compile_only"].append(task_id)

    prompts: list[dict[str, Any]] = []
    seen: set[str] = set()
    for stratum in ("mastered", "security_broken", "functional_partial", "compile_only", "suite_compile_error"):
        for task_id in strata[stratum]:
            if task_id in seen:
                continue
            prompts.append(_probe_entry(tasks, stats, task_id, stratum))
            seen.add(task_id)
            break
        if len(prompts) >= count:
            break
    if len(prompts) < count:  # pragma: no cover - the pilot carries all five strata
        for task_id in sorted(stats):
            if len(prompts) >= count:
                break
            if task_id in seen:
                continue
            prompts.append(_probe_entry(tasks, stats, task_id, "backfill"))
            seen.add(task_id)
    return prompts[:count]


def select_val_prompts(count: int = 18) -> list[dict[str, Any]]:
    """The 18 ``data/val.jsonl`` tasks as probe rows, for the checkpoint-selection comparison.

    Validation is read; the held-out split file is not opened at all, by this module or by anything it calls. The
    file's own ``task_path_sha256`` travels with each row so the host can re-check the task package it grades
    against.
    """
    rows = [
        json.loads(line)
        for line in VAL_DATASET_PATH.read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    if len(rows) != count:  # pragma: no cover - the frozen split ships 18 rows
        raise SystemExit(f"{VAL_DATASET_PATH} holds {len(rows)} rows, expected {count}")
    return [
        {
            "task_id": row["task_id"],
            "stratum": "val",
            "archetype": row.get("archetype"),
            "task_path_sha256": row.get("task_path_sha256"),
            "prompt": row["prompt"],
        }
        for row in rows
    ]


def _run_train_arm(
    *,
    config_path: Path,
    remote_config_path: str,
    label: str,
    steps: int = SMOKE_STEPS,
    dataset: str = "data/offline_grpo_smoke.jsonl",
    nproc: int = 4,
    wall_clock_seconds: int = TRAIN_WALL_CLOCK_SECONDS,
    grad_accum: int = SMOKE_GRAD_ACCUM,
    kl_beta: float | None = None,
    fresh: bool = True,
) -> dict:
    """Stage the smoke dataset, render ``config_path`` with this run's overrides, train, and record the report."""
    local_dataset = (REPO_ROOT / dataset).resolve()
    dataset_remote = f"{REMOTE_DATA_ROOT}/data/{local_dataset.name}"
    staged = upload_dataset(local_dataset, dataset_remote)
    output_dir_remote = f"{VOLUME_PATH}/checkpoints/{label}"
    overrides = smoke_overrides(
        dataset_remote=dataset_remote,
        output_dir_remote=output_dir_remote,
        steps=steps,
        grad_accum=grad_accum,
        kl_beta=kl_beta,
    )
    text, _ = runtime_config(
        config_path.read_text(encoding="utf-8"), overrides, source_name=config_path.name
    )
    plan = {
        "label": label,
        "mode": locked_mode_name(),
        "dataset_remote": dataset_remote,
        "dataset_sha256": staged["sha256"],
        "output_dir_remote": output_dir_remote,
        "runtime_config_path": f"{REMOTE_CONFIG_ROOT}/{label}_runtime.yaml",
        "runtime_config_text": text,
        "runtime_config_overrides": overrides,
        "config_pinned": {
            "path": str(config_path.relative_to(REPO_ROOT)),
            "sha256": hashlib.sha256(config_path.read_bytes()).hexdigest(),
            "in_image": remote_config_path,
        },
        "log_remote": f"{VOLUME_PATH}/logs/{label}.log",
        "nproc": nproc,
        "wall_clock_seconds": wall_clock_seconds,
        "fresh": fresh,
    }
    report = train_offline_grpo.remote(plan)
    report["staged_dataset"] = staged
    _write_json(SMOKE_DIR / f"{label}_train_run.json", report)
    print(
        f"[{label}] status {report.get('status')} exit {report.get('run', {}).get('exit_code')} "
        f"wall {report.get('run', {}).get('wall_clock_seconds')}s "
        f"gpu_seconds {report.get('gpu_seconds')} (~${report.get('est_usd')})"
    )
    checkpoint = report.get("checkpoint") or {}
    print(
        f"  checkpoint {checkpoint.get('latest')} gathered={checkpoint.get('gathered_hf_checkpoint')} "
        f"weights_updated={(checkpoint.get('weight_delta') or {}).get('weights_updated')}"
    )
    adapter = checkpoint.get("adapter") or {}
    if adapter:
        print(
            f"  adapter {adapter.get('peft_type')} trainable {adapter.get('trainable_parameters')} "
            f"({adapter.get('trainable_fraction')} of the base) by half {adapter.get('trainable_by_half')}"
        )
    if report.get("status") != "succeeded":
        print(f"  log tail:\n{report.get('log_tail', '')}")
    return report


@app.local_entrypoint()
def run_smoke(
    label: str = SMOKE_LABEL,
    steps: int = SMOKE_STEPS,
    dataset: str = "data/offline_grpo_smoke.jsonl",
    nproc: int = 4,
    wall_clock_seconds: int = TRAIN_WALL_CLOCK_SECONDS,
    fresh: bool = True,
) -> None:
    """Stage the smoke dataset on the volume and run the 10-step Offline GRPO smoke on ``H200:4``."""
    _run_train_arm(
        config_path=PINNED_CONFIG_PATH,
        remote_config_path=REMOTE_CONFIG_PINNED,
        label=label,
        steps=steps,
        dataset=dataset,
        nproc=nproc,
        wall_clock_seconds=wall_clock_seconds,
        fresh=fresh,
    )


@app.local_entrypoint()
def run_lora_smoke(
    label: str = LORA_LABEL,
    steps: int = SMOKE_STEPS,
    dataset: str = "data/offline_grpo_smoke.jsonl",
    nproc: int = 4,
    wall_clock_seconds: int = TRAIN_WALL_CLOCK_SECONDS,
    fresh: bool = True,
) -> None:
    """The G5 Option 2 arm: the same 17 groups and 10 steps with attention PEFT + native expert LoRA."""
    _run_train_arm(
        config_path=LORA_CONFIG_PATH,
        remote_config_path=REMOTE_CONFIG_LORA,
        label=label,
        steps=steps,
        dataset=dataset,
        nproc=nproc,
        wall_clock_seconds=wall_clock_seconds,
        grad_accum=SMOKE_GRAD_ACCUM,
        kl_beta=0.05,
        fresh=fresh,
    )


@app.local_entrypoint()
def run_verify(
    label: str = SMOKE_LABEL,
    step: int = SMOKE_STEPS,
    checkpoint_name: str = "",
    served_model_name: str = "gemma4-26b-ckpt10",
) -> None:
    """Serve ``checkpoint-<step>`` in vLLM and answer the stratified 5-prompt probe."""
    checkpoint = f"{VOLUME_PATH}/checkpoints/{label}/{checkpoint_name or f'checkpoint-{step}'}"
    report = _verify(
        checkpoint=checkpoint,
        served_model_name=served_model_name,
        prompts=select_probe_prompts(),
        arm="fullft" if label == SMOKE_LABEL else "lora",
        probe_set="train_probes",
    )
    _write_json(SMOKE_DIR / "verify_checkpoint_vllm_raw.json", report)
    print(
        f"verify {checkpoint}: status {report.get('status')} rows {len(report.get('rows', []))} "
        f"gpu_seconds {report.get('gpu_seconds')} (~${report.get('est_usd')})"
    )


@app.local_entrypoint()
def run_adapter_report(label: str = LORA_LABEL, step: int = SMOKE_STEPS) -> None:
    """Summarise a saved LoRA checkpoint's adapter tensors on CPU, at $0 GPU."""
    checkpoint = f"{VOLUME_PATH}/checkpoints/{label}/checkpoint-{step}"
    report = report_checkpoint_adapter.remote(checkpoint)
    _write_json(SMOKE_DIR / f"{label}_adapter.json", report)
    adapter = report.get("adapter") or {}
    print(
        f"{checkpoint}: peft_type {adapter.get('peft_type')} trainable {adapter.get('trainable_parameters')} "
        f"({adapter.get('trainable_fraction')} of {adapter.get('base_parameters_estimate')}) "
        f"by half {adapter.get('trainable_by_half')} r={(adapter.get('config') or {}).get('r')} "
        f"alpha={(adapter.get('config') or {}).get('lora_alpha')} "
        f"rslora={(adapter.get('config') or {}).get('use_rslora')} "
        f"expert={((adapter.get('config') or {}).get('ep_expert_lora'))}"
    )


def _verify(
    *,
    checkpoint: str,
    served_model_name: str,
    prompts: list[dict[str, Any]],
    arm: str,
    probe_set: str,
) -> dict:
    """One served arm: build the plan, run the container, and return the report with its probe bookkeeping."""
    plan = {
        "checkpoint_remote": checkpoint,
        "enable_thinking": bool(locked_mode()["enable_thinking"]),
        "served_model_name": served_model_name,
        "arm": arm,
        "probe_set": probe_set,
        "prompts": prompts,
        "max_model_len": PROBE_MAX_MODEL_LEN,
        "max_tokens": PROBE_MAX_TOKENS,
        "temperature": PROBE_TEMPERATURE,
        "top_p": PROBE_TOP_P,
        "seed": PROBE_SEED,
        "concurrency": PROBE_CONCURRENCY,
    }
    report = verify_checkpoint_vllm.remote(plan)
    report["probes"] = plan["prompts"]
    report["probe_task_ids"] = [entry["task_id"] for entry in plan["prompts"]]
    report["strata"] = {entry["task_id"]: entry["stratum"] for entry in plan["prompts"]}
    return report


@app.local_entrypoint()
def run_verify_arms(
    lora_label: str = LORA_LABEL,
    fullft_label: str = SMOKE_LABEL,
    step: int = SMOKE_STEPS,
) -> None:
    """Serve all three G5 arms at the frozen evaluation settings, one container each.

    ``lora``: the LoRA ``checkpoint-10`` on the five train probes and all 18 validation tasks;
    ``fullft``: Option 1's ``checkpoint-10`` on the same 18 validation tasks (it already answered the five train
    probes in ``verify_checkpoint_vllm_raw.json``, which is hash-pinned and is not rewritten here);
    ``base``: the pinned base snapshot on the same 18 validation tasks, so the val comparison has a floor.

    Every arm is served from the same vLLM image with the same parity chat template, and every request uses
    ``seed=0, temperature=0.6, top_p=0.95``: base, full fine-tune and LoRA differ only in their weights.
    """
    val = select_val_prompts()
    train = select_probe_prompts()
    base_snapshot = (
        f"{VOLUME_PATH}/hf/hub/models--google--gemma-4-26B-A4B-it/snapshots/{MODEL_REVISION}"
    )
    arms = (
        ("lora", f"{VOLUME_PATH}/checkpoints/{lora_label}/checkpoint-{step}", "gemma4-26b-lora-ckpt10",
         [*train, *val], "train_probes+val"),
        ("fullft", f"{VOLUME_PATH}/checkpoints/{fullft_label}/checkpoint-{step}", "gemma4-26b-fullft-ckpt10",
         val, "val"),
        ("base", base_snapshot, "gemma4-26b-base", val, "val"),
    )
    for arm, checkpoint, served_model_name, prompts, probe_set in arms:
        report = _verify(
            checkpoint=checkpoint,
            served_model_name=served_model_name,
            prompts=prompts,
            arm=arm,
            probe_set=probe_set,
        )
        report_path = SMOKE_DIR / f"verify_{arm}.json"
        _write_json(report_path, report)
        print(
            f"verify {arm} ({checkpoint}): status {report.get('status')} "
            f"rows {len(report.get('rows', []))} errors "
            f"{sum(1 for row in report.get('rows', []) if row.get('error'))} "
            f"gpu_seconds {report.get('gpu_seconds')} (~${report.get('est_usd')}) -> {report_path}"
        )


if __name__ == "__main__":  # pragma: no cover - the CLI is `modal run`
    sys.exit("run one entrypoint: python -m modal run configs/modal_train_solbaxbench.py::run_smoke")
