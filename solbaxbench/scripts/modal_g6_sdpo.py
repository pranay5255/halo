"""Modal H200:4 runner for G6 T6.4-T6.6 self-distillation / SDPO experiments.

    .venv/bin/python -m scripts.run_g6_sdpo_suite --stages all

Two separate training images keep Experiment 1 (Vanilla Halo SDPG) strictly clean:

- ``vanilla_image``       stock ``public.ecr.aws/whitecircle/halo:hopper-1.3.0`` with zero Halo core overrides;
                          only the locked ``gemma4-nothink-offline.jinja`` parity template is added.
- ``sdpo_patched_image``  same base image plus the three backwards-compatible SDPO patch files from the local
                          ``halo-private`` checkout (``halo/configs/distillation.py``,
                          ``halo/trainers/distillation/self_distillation.py``,
                          ``scripts/training/distillation/self_distill.py``).

Both run ``torchrun --nproc_per_node=4 /workspace/scripts/training/distillation/self_distill.py <config>`` on
``H200:4`` with 320 GiB host memory (so 4 ranks staging a frozen 26B reference never hit host OOM), audit the
gathered HF checkpoint and weight deltas against both the base snapshot and ``r2_fullft/checkpoint-26``, commit
Modal Volume v2 ``halo-runs``, and exit immediately.
"""

from __future__ import annotations

import ast
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time
from typing import Any, Mapping, Sequence

import modal

from scripts import modal_g6_runner as g6_modal

REPO_ROOT = Path(__file__).resolve().parents[1]
HALO_ROOT = REPO_ROOT.parent
TEMPLATE_PATH = REPO_ROOT / "configs" / "templates" / "gemma4-nothink-offline.jinja"
REMOTE_TEMPLATE = "/workspace/jinja-templates/gemma4/gemma4-nothink-offline.jinja"

VOLUME_NAME = g6_modal.VOLUME_NAME
VOLUME_PATH = g6_modal.VOLUME_PATH
TRAINING_IMAGE = g6_modal.TRAINING_IMAGE
H200_USD_PER_GPU_SECOND = g6_modal.H200_USD_PER_GPU_SECOND
TRAIN_GPU_COUNT = 4
TRAIN_CPU = 32
TRAIN_MEMORY_MIB = 327680
TRAIN_FUNCTION_TIMEOUT = 1500
TRAIN_WALL_CLOCK_SECONDS = 1320

CPU_CORE_USD_PER_SECOND = 0.00003800
MEMORY_GIB_USD_PER_SECOND = 0.00000600

PATCHED_HALO_FILES: tuple[tuple[Path, str], ...] = (
    (HALO_ROOT / "halo" / "configs" / "distillation.py", "/workspace/halo/configs/distillation.py"),
    (
        HALO_ROOT / "halo" / "trainers" / "distillation" / "self_distillation.py",
        "/workspace/halo/trainers/distillation/self_distillation.py",
    ),
    (
        HALO_ROOT / "scripts" / "training" / "distillation" / "self_distill.py",
        "/workspace/scripts/training/distillation/self_distill.py",
    ),
)

PATCHED_TEST_FILES: tuple[tuple[Path, str], ...] = (
    (
        HALO_ROOT / "tests" / "cpu" / "trainers" / "test_self_distillation_trainer.py",
        "/workspace/tests/cpu/trainers/test_self_distillation_trainer.py",
    ),
    (
        HALO_ROOT / "tests" / "cpu" / "trainers" / "test_self_distillation_chunked_loss.py",
        "/workspace/tests/cpu/trainers/test_self_distillation_chunked_loss.py",
    ),
    (
        HALO_ROOT / "tests" / "cpu" / "data" / "test_self_distill_collator.py",
        "/workspace/tests/cpu/data/test_self_distill_collator.py",
    ),
)

_OOM_RE = re.compile(r"(CUDA out of memory|OutOfMemoryError|CUBLAS_STATUS_ALLOC_FAILED|torch\.OutOfMemoryError)", re.I)

app = modal.App("solbaxbench-g6-sdpo")
volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")

vanilla_image = (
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
)

sdpo_patched_image = vanilla_image
for _local_src, _remote_dst in PATCHED_HALO_FILES:
    if _local_src.is_file():
        sdpo_patched_image = sdpo_patched_image.add_local_file(str(_local_src), _remote_dst)

test_image = sdpo_patched_image
for _local_src, _remote_dst in PATCHED_TEST_FILES:
    if _local_src.is_file():
        test_image = test_image.add_local_file(str(_local_src), _remote_dst)
if (HALO_ROOT / "tests" / "common").is_dir():
    test_image = test_image.add_local_dir(str(HALO_ROOT / "tests" / "common"), "/workspace/tests/common")


def _load_sdpo_metric_line(line: str) -> dict[str, Any] | None:
    """Parse one trainer metric log line (supporting loss, sft_loss, opd_loss, grad_norm)."""
    text = line.strip()
    if not (text.startswith("{") and text.endswith("}")):
        return None
    for parse in (json.loads, ast.literal_eval):
        try:
            candidate = parse(text)
        except (ValueError, SyntaxError):
            continue
        if not isinstance(candidate, dict):
            continue
        if not any(key in candidate for key in ("loss", "sft_loss", "opd_loss", "grad_norm")):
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


def _run_self_distill(command: Sequence[str], *, deadline_seconds: float, log_path: Path) -> dict[str, Any]:
    """Run ``torchrun ... self_distill.py`` under a hard wall clock, sampling GPU memory and step metrics."""
    started = time.monotonic()
    lines: list[str] = []
    steps: list[dict[str, Any]] = []
    process = subprocess.Popen(
        list(command),
        cwd="/workspace",
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        encoding="utf-8",
        errors="replace",
        bufsize=1,
        start_new_session=True,
    )
    sampler = g6_modal._MemorySampler()
    sampler.start()

    def reader() -> None:
        assert process.stdout is not None
        for raw in process.stdout:
            line = raw.rstrip("\n")
            lines.append(line)
            print(line, flush=True)
            metric = _load_sdpo_metric_line(line)
            if metric is not None:
                steps.append({"seconds": round(time.monotonic() - started, 2), **metric})

    thread = threading.Thread(target=reader, daemon=True)
    thread.start()
    timed_out = False
    while process.poll() is None:
        if time.monotonic() - started > deadline_seconds:
            timed_out = True
            g6_modal._terminate_group(process)
            break
        time.sleep(2)
    thread.join(timeout=120)
    memory = sampler.finish()
    elapsed = round(time.monotonic() - started, 1)
    log_path.parent.mkdir(parents=True, exist_ok=True)
    log_path.write_text("\n".join(lines) + "\n", encoding="utf-8")
    tail = g6_modal._redact("\n".join(lines[-80:]))
    full_tail = "\n".join(lines[-200:])
    return {
        "exit_code": process.returncode,
        "timed_out": timed_out,
        "oom": bool(_OOM_RE.search(full_tail)),
        "wall_clock_seconds": elapsed,
        "log_path": str(log_path),
        "log_lines": len(lines),
        "log_tail": tail,
        "metrics": steps,
        "memory": memory,
    }


def _train_impl(plan: Mapping[str, Any], *, patched: bool) -> dict[str, Any]:
    started = time.monotonic()
    volume.reload()
    for subdir in ("hf", "hf/datasets", "tmp", "checkpoints", "solbaxbench/data/sdpo_suite", "solbaxbench/configs", "logs"):
        (Path(VOLUME_PATH) / subdir).mkdir(parents=True, exist_ok=True)

    runtime_path = Path(plan["runtime_config_path"])
    runtime_path.parent.mkdir(parents=True, exist_ok=True)
    runtime_path.write_text(plan["runtime_config_text"], encoding="utf-8")

    dataset_remote = Path(plan["dataset_remote"])
    if not dataset_remote.is_file():
        return g6_modal._billed({"status": "failed", "reason": f"dataset {dataset_remote} not on volume"}, started)
    dataset_sha256 = hashlib.sha256(dataset_remote.read_bytes()).hexdigest()
    if dataset_sha256 != plan["dataset_sha256"]:
        return g6_modal._billed(
            {
                "status": "failed",
                "reason": f"staged dataset sha {dataset_sha256} != expected {plan['dataset_sha256']}",
            },
            started,
        )
    if not Path(REMOTE_TEMPLATE).is_file():
        return g6_modal._billed({"status": "failed", "reason": f"missing template {REMOTE_TEMPLATE}"}, started)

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
        "arm": plan.get("arm"),
        "patched_halo": patched,
        "started_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gpu": f"H200:{TRAIN_GPU_COUNT}",
        "image": TRAINING_IMAGE,
        "model": dict(plan["model"]),
        "dataset": {
            "remote": str(dataset_remote),
            "sha256": dataset_sha256,
            "rows": len(dataset_rows),
        },
        "runtime_config": {
            "path": str(runtime_path),
            "sha256": hashlib.sha256(runtime_path.read_bytes()).hexdigest(),
            "text": plan["runtime_config_text"],
            "effective": plan.get("runtime_config_effective"),
        },
        "output_dir": str(output_dir),
    }

    command = [
        "torchrun",
        f"--nproc_per_node={int(plan.get('nproc', TRAIN_GPU_COUNT))}",
        "/workspace/scripts/training/distillation/self_distill.py",
        str(runtime_path),
    ]
    report["command"] = " ".join(command)
    run = _run_self_distill(
        command,
        deadline_seconds=float(plan.get("wall_clock_seconds", TRAIN_WALL_CLOCK_SECONDS)),
        log_path=Path(plan["log_remote"]),
    )
    report["run"] = {key: value for key, value in run.items() if key != "log_tail"}
    report["log_tail"] = run["log_tail"]
    report["oom"] = bool(run.get("oom"))

    ckpt_report = g6_modal._checkpoint_report(output_dir, plan["label"], plan["base_snapshot"])
    # Also compute weight delta vs warm-start R2 checkpoint so we prove the SDPO/SDPG update actually moved R2.
    warm_start = plan.get("warm_start_path")
    latest_path = ckpt_report.get("latest_path")
    if warm_start and latest_path and Path(warm_start).is_dir() and Path(latest_path).is_dir():
        try:
            w_map, _ = g6_modal._weight_map(Path(latest_path))
            ws_map, _ = g6_modal._weight_map(Path(warm_start))
            names = g6_modal._pick_delta_tensors(w_map, ws_map)
            deltas = g6_modal._delta_norm(Path(latest_path), Path(warm_start), names, ws_map)
            ckpt_report["weight_delta_vs_warm_start"] = {
                "warm_start": str(warm_start),
                "tensors": deltas,
                "weights_updated": bool(deltas) and all(entry.get("changed") for entry in deltas),
                "attention_changed": any(entry.get("changed") and ".self_attn." in entry["tensor"] for entry in deltas),
                "expert_changed": any(entry.get("changed") and ".experts." in entry["tensor"] for entry in deltas),
            }
        except Exception as exc:  # noqa: BLE001 - diagnostic only
            ckpt_report["weight_delta_vs_warm_start"] = {"compared": False, "reason": str(exc)[:300]}

    report["checkpoint"] = ckpt_report
    report["status"] = "succeeded" if run["exit_code"] == 0 and not run["timed_out"] else "failed"
    if report["status"] == "succeeded" and not ckpt_report.get("gathered_hf_checkpoint"):
        report["status"] = "failed"
        report["reason"] = "no gathered HF checkpoint was saved"
    volume.commit()
    report = g6_modal._billed(report, started)
    volume.commit()
    return report


@app.function(image=test_image, cpu=4, memory=8192, timeout=300)
def run_halo_sdpo_cpu_tests() -> dict[str, Any]:
    """Verify the patched Halo self-distillation code passes all unit tests inside the real training image."""
    started = time.monotonic()
    cmd = [
        "pytest",
        "tests/cpu/trainers/test_self_distillation_trainer.py",
        "tests/cpu/trainers/test_self_distillation_chunked_loss.py",
        "tests/cpu/data/test_self_distill_collator.py",
        "-v",
    ]
    proc = subprocess.run(cmd, cwd="/workspace", capture_output=True, text=True)
    elapsed = round(time.monotonic() - started, 2)
    est_usd = round(elapsed * (4 * CPU_CORE_USD_PER_SECOND + 8.0 * MEMORY_GIB_USD_PER_SECOND), 6)
    return {
        "schema_version": "solbaxbench.g6_halo_sdpo_cpu_tests.v1",
        "ok": proc.returncode == 0,
        "returncode": proc.returncode,
        "elapsed_seconds": elapsed,
        "est_usd": est_usd,
        "stdout_tail": proc.stdout[-4000:],
        "stderr_tail": proc.stderr[-2000:],
        "verified_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


@app.function(
    image=vanilla_image,
    gpu=f"H200:{TRAIN_GPU_COUNT}",
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT,
    cpu=TRAIN_CPU,
    memory=TRAIN_MEMORY_MIB,
)
def train_sdpg_vanilla(plan: dict) -> dict[str, Any]:
    """Run stock unmodified Halo 1.3.0 ``scripts/training/distillation/self_distill.py`` (Experiment 1)."""
    return _train_impl(plan, patched=False)


@app.function(
    image=sdpo_patched_image,
    gpu=f"H200:{TRAIN_GPU_COUNT}",
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT,
    cpu=TRAIN_CPU,
    memory=TRAIN_MEMORY_MIB,
)
def train_sdpo_patched(plan: dict) -> dict[str, Any]:
    """Run patched Halo ``scripts/training/distillation/self_distill.py`` with SDPO extensions (Experiments 2 & 3)."""
    return _train_impl(plan, patched=True)


def remote_call(function, *args):
    """Call one Modal function inside an ephemeral app run."""
    with app.run():
        return function.remote(*args)


if __name__ == "__main__":  # pragma: no cover
    sys.exit("this module is called by scripts/run_g6_sdpo_suite.py, not run directly")
