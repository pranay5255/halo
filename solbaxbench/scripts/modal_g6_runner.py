"""G6's paid-GPU runner: one reusable round, three container functions, nothing resident.

The G6 round is a pipeline, not a script: sample ``G=8`` rollouts from a base model, grade them with Foundry
``E1-E3_partial``, top up the hard prompts to ``G=16``, score them with White Circle, build the Offline GRPO JSONL,
train it, and evaluate the result on ``data/val.jsonl``. Only three of those stages need a GPU, and each one boots,
works, commits to Modal Volume v2 ``halo-runs`` and exits:

    rollout_batch   one ``vllm serve`` session on ``H200``, answers a planned job list, stops vLLM, returns rows
    eval_val_3seed  the same session shape for the 18 ``data/val.jsonl`` prompts at seeds 0, 1, 2
    train_round     ``torchrun scripts/training/grpo/offline.py`` on ``H200:4``, audits the merged checkpoint

``scripts/run_g6_round.py`` is the host orchestrator that calls them; this module owns everything that runs inside a
container, plus the two host-side helpers it shares with the orchestrator (``render_runtime_config`` and
``upload_dataset``).

Two properties the G6 plan depends on:

1. **A round can start from a Hub snapshot or from the previous round's merged checkpoint.** ``plan["model"]`` says
   which: ``{"kind": "hub", ...}`` resolves the pinned Hub revision out of the volume's HF cache, ``{"kind":
   "volume", "path": "/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-2"}`` serves a trained checkpoint directly.
   Round 1 is the Hub arm; rounds 2 and 3 are the volume arm, which is why the runtime config renders
   ``model_name_or_path`` as that path and drops ``model_revision`` entirely instead of passing ``null``.
2. **Every completion carries the engine's own tokens.** ``prompt_token_ids``, ``token_ids`` and the per-token
   strings travel with ``content``, so ``scripts/score_offline_grpo_solbax.py`` can rebuild each trainer row from the
   tokens the policy actually wrote and refuse a row that drifts by one character
   (``runtime_settings.assert_row_parity``).

Rows are also appended to a progress file on the volume as they land, so a session that dies mid-batch leaves the
work it finished behind: the orchestrator reads that file back and re-plans only the missing samples.
"""

from __future__ import annotations

import ast
from concurrent.futures import ThreadPoolExecutor, as_completed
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
G4_SETTINGS_PATH = REPO_ROOT / "configs" / "g4_inference.json"
G4_SETTINGS_REMOTE = "/opt/g4_inference.json"
RUNTIME_SETTINGS_PATH = REPO_ROOT / "configs" / "runtime_settings.json"
RUNTIME_SETTINGS_REMOTE = "/opt/runtime_settings.json"
LORA_CONFIG_PATH = REPO_ROOT / "configs" / "gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml"
TEMPLATE_PATH = REPO_ROOT / "configs" / "templates" / "gemma4-nothink-offline.jinja"

VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
REMOTE_DATA_ROOT = f"{VOLUME_PATH}/solbaxbench"
SERVED_TEMPLATE = "/opt/templates/gemma4-nothink-offline.jinja"
REMOTE_TEMPLATE = "/workspace/jinja-templates/gemma4/gemma4-nothink-offline.jinja"
REMOTE_CONFIG_LORA = "/opt/solbaxbench/offline-grpo-nothink-lora.yaml"

MODEL_ID = "google/gemma-4-26B-A4B-it"
MODEL_REVISION = "4d7ae4984b7db7de8f8457170b3f1a419ee76d52"
TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:hopper-1.3.0"
VLLM_IMAGE = "public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0"
SERVED_MODEL_NAME = "gemma4-26b-g6"

# Modal's H200 list price, read the same way the G4 runner reads it, so a G6 report's dollars are comparable with
# the G4 and G5 ones beside it.
H200_USD_PER_GPU_SECOND = 0.001386
SERVER = "http://127.0.0.1:8000"
SERVER_STARTUP_BUDGET_SECONDS = 15 * 60
COMMIT_EVERY_ROWS = 120
ROLLOUT_FUNCTION_TIMEOUT = 3 * 60 * 60
TRAIN_GPU_COUNT = 4
# A full-FT round is a bounded call. R1b-FullFT trained its epoch in 368 s on this workload, so 1000 s covers start-up,
# training, the gathered save and the checkpoint audit, and it is the ceiling Modal enforces: the orchestrator passes it
# again per call (``train_round.with_options(timeout=...)``) and derives stage F's budget reserve from it, so the three
# numbers stay one number.
TRAIN_FUNCTION_TIMEOUT = 1000
READ_FUNCTION_TIMEOUT = 10 * 60
_SECRETS = (re.compile(r"hf_[A-Za-z0-9]{20,}"), re.compile(r"(?i)(authorization:\s*bearer\s+)\S+"))


def _settings() -> dict[str, Any]:
    """The pinned serving settings, on the host or from the copy the vLLM image carries.

    An image that carries neither (the CPU staging image) gets ``{}`` rather than an import-time crash: every function
    in this module is imported in every image, and a module-scope raise turns one missing file into a crash loop on a
    function that never needed it. ``_generate`` refuses to serve when the settings are absent.
    """
    for path in (G4_SETTINGS_PATH, Path(G4_SETTINGS_REMOTE)):
        if path.is_file():
            return json.loads(path.read_text(encoding="utf-8"))
    return {}


SETTINGS = _settings()

app = modal.App("solbaxbench-g6-runner")

vllm_image = (
    modal.Image.from_registry(VLLM_IMAGE)
    .entrypoint([])
    .run_commands(
        "ln -sf /usr/bin/python3 /usr/local/bin/python3",
        "ln -sf /usr/bin/python3 /usr/local/bin/python",
        f"python3 -m pip install --no-cache-dir 'modal=={modal.__version__}'",
    )
    .env(
        {
            "VLLM_SERVER_DEV_MODE": "0",
            "HF_HOME": f"{VOLUME_PATH}/hf",
            "HF_HUB_CACHE": f"{VOLUME_PATH}/hf/hub",
            "HF_HUB_ENABLE_HF_TRANSFER": "0",
        }
    )
    .add_local_file(str(G4_SETTINGS_PATH), G4_SETTINGS_REMOTE)
    .add_local_file(str(RUNTIME_SETTINGS_PATH), RUNTIME_SETTINGS_REMOTE)
    .add_local_file(str(TEMPLATE_PATH), SERVED_TEMPLATE)
)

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
    .add_local_file(str(LORA_CONFIG_PATH), REMOTE_CONFIG_LORA)
    .add_local_file(str(RUNTIME_SETTINGS_PATH), RUNTIME_SETTINGS_REMOTE)
)

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")
staging_image = modal.Image.debian_slim()


# --- Host-side helpers (no GPU, no container) ----------------------------------------------------


def remote_call(function, *args):
    """Call one of this app's functions from a plain host script.

    Modal hydrates a function's metadata inside an app run, so a script that is not launched with ``modal run`` has to
    enter one. ``scripts/run_g6_round.py`` is exactly that script, and every GPU call it makes goes through here.
    """
    with app.run():
        return function.remote(*args)


def render_runtime_config(
    pinned_text: str, overrides: Mapping[str, Any], *, source_name: str, drop_keys: Sequence[str] = ()
) -> tuple[str, dict[str, Any]]:
    """Render the effective Halo YAML: the pinned LoRA file with this round's overrides applied.

    ``drop_keys`` exists for one reason: rounds 2 and 3 train from a volume checkpoint, and a ``model_revision`` left
    in the YAML would be handed to ``from_pretrained`` as a Hub revision for a local path. Dropping the key is the
    honest spelling of "this arm has no Hub revision", where ``model_revision: null`` would be a YAML null that Halo
    has to tolerate. Every other key keeps its pinned value.
    """
    import yaml

    effective = yaml.safe_load(pinned_text) or {}
    pinned = dict(effective)
    for key in drop_keys:
        effective.pop(key, None)
    effective.update({key: value for key, value in overrides.items()})
    header = (
        f"# Rendered by scripts/modal_g6_runner.py from {source_name} "
        "(sha256 of the pinned file is recorded beside this run).\n"
        "# Every key here is either declared by the pinned file or accepted by Halo's OfflineGRPOConfig /\n"
        "# TrainingArguments (gate_evidence/G4/offline_grpo_config_cpu_check.json, 0 unknown keys).\n"
    )
    text = header + yaml.safe_dump(effective, sort_keys=True, default_flow_style=False)
    return text, {"pinned": pinned, "effective": effective, "overrides": dict(overrides), "drop_keys": list(drop_keys)}


@app.function(image=staging_image, volumes={VOLUME_PATH: volume}, timeout=5 * 60)
def ensure_volume_dirs(paths: list[str]) -> list[str]:
    """Create volume directories (and commit), so a following batched upload has a parent to write into."""
    created: list[str] = []
    for path in paths:
        target = Path(VOLUME_PATH) / volume_relative(path)
        target.mkdir(parents=True, exist_ok=True)
        created.append(str(target))
    volume.commit()
    return created


def volume_relative(remote: str) -> str:
    """A volume path as the container sees it relative to the mount, tolerating either spelling.

    ``ensure_volume_dirs`` joins its argument onto ``/mnt/halo``, so an already-absolute ``/mnt/halo/...`` path would
    become ``/mnt/halo/mnt/halo/...``: the directory that gets created is then not the one the next write needs, and a
    batched upload drops its file silently. One normaliser, used by every volume helper, removes that trap.
    """
    text = str(remote).strip()
    prefix = f"{VOLUME_PATH}/"
    while text.startswith(prefix):
        text = text[len(prefix):]
    return text.strip("/")


@app.function(image=staging_image, volumes={VOLUME_PATH: volume}, timeout=READ_FUNCTION_TIMEOUT)
def read_volume_text(paths: list[str]) -> dict[str, str | None]:
    """Read files back off the volume, for the recovery path when a GPU session died before returning."""
    out: dict[str, str | None] = {}
    for path in paths:
        target = Path(VOLUME_PATH) / volume_relative(path)
        out[path] = target.read_text(encoding="utf-8") if target.is_file() else None
    return out


@app.function(image=staging_image, volumes={VOLUME_PATH: volume}, timeout=READ_FUNCTION_TIMEOUT)
def write_volume_file(remote: str, payload: bytes) -> dict[str, Any]:
    """Write one file into the volume and commit, returning what actually landed.

    The bytes travel as the argument rather than through ``batch_upload``: the upload path can drop a file whose
    parent directory is missing, and "the upload returned without raising" is not the same claim as "the trainer will
    find this dataset". The hash this returns is read back off the written file, and the host compares it with the
    local one before any GPU second is spent.
    """
    target = Path(VOLUME_PATH) / volume_relative(remote)
    target.parent.mkdir(parents=True, exist_ok=True)
    target.write_bytes(payload)
    written = target.read_bytes()
    if written != payload:
        raise RuntimeError(f"{target} did not read back as it was written")
    volume.commit()
    return {
        "path": str(target),
        "bytes": len(written),
        "sha256": hashlib.sha256(written).hexdigest(),
        "exists_after_commit": target.is_file(),
    }


def upload_file(local: Path, remote: str) -> dict[str, Any]:
    """Stage one file on the volume and prove it landed byte for byte."""
    if not local.is_file():
        raise SystemExit(f"{local} does not exist")
    payload = local.read_bytes()
    written = remote_call(write_volume_file, remote, payload)
    local_sha = hashlib.sha256(payload).hexdigest()
    if written["sha256"] != local_sha:
        raise RuntimeError(
            f"{local} hashes to {local_sha}, the volume holds {written['sha256']} at {written['path']}"
        )
    return {
        "local": str(local),
        "remote": written["path"],
        "bytes": len(payload),
        "sha256": local_sha,
        "exists_after_commit": written["exists_after_commit"],
    }


def fetch_volume_rows(remote: str) -> list[dict[str, Any]]:
    """Recover a progress file's rows from the volume (used only when a session did not return its rows)."""
    payload = remote_call(read_volume_text, [remote]).get(remote)
    if not payload:
        return []
    rows: list[dict[str, Any]] = []
    for line in payload.splitlines():
        if line.strip():
            rows.append(json.loads(line))
    return rows


# --- In-container helpers -----------------------------------------------------------------------


def _redact(text: str) -> str:
    for pattern in _SECRETS:
        text = pattern.sub("<redacted>", text)
    return text


def _get(path: str, timeout: float = 5.0) -> dict | None:
    try:
        with urllib.request.urlopen(f"{SERVER}{path}", timeout=timeout) as response:
            if path == "/health":
                return {"ok": response.status == 200}
            return json.loads(response.read().decode())
    except (urllib.error.URLError, OSError, TimeoutError, ValueError):
        return None


def _post(path: str, body: dict, timeout: float) -> dict:
    request = urllib.request.Request(
        f"{SERVER}{path}", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode())
    except urllib.error.HTTPError as error:
        return {"http_error": error.code, "body": _redact(error.read().decode(errors="replace")[:600])}


def _stop(process: subprocess.Popen) -> None:
    """Terminate vLLM and wait for it, so the container exits with no child still holding the GPU."""
    process.terminate()
    try:
        process.wait(timeout=120)
    except subprocess.TimeoutExpired:  # pragma: no cover - a wedged engine
        process.kill()
        process.wait(timeout=60)


def _resolve_model_path(model: Mapping[str, Any]) -> tuple[str, dict[str, Any]]:
    """The directory vLLM serves: the pinned Hub snapshot, or a trained checkpoint on the volume."""
    if model["kind"] == "hub":
        from huggingface_hub import snapshot_download

        started = time.time()
        path = snapshot_download(repo_id=model["path"], revision=model["revision"])
        return path, {
            "source": "hub",
            "hub_id": model["path"],
            "requested_revision": model["revision"],
            "path_has_revision": model["revision"] in path,
            "seconds": round(time.time() - started, 1),
        }
    path = str(model["path"])
    if not (Path(path) / "config.json").is_file():
        raise RuntimeError(f"checkpoint {path} carries no config.json; nothing to serve")
    return path, {"source": "volume", "path": path}


def _generate(plan: Mapping[str, Any], *, kind: str) -> dict[str, Any]:
    """Serve one model with the pinned template, answer the plan's jobs, stop vLLM, return the rows."""
    started = time.time()
    model = plan["model"]
    report: dict[str, Any] = {
        "label": plan["label"],
        "kind": kind,
        "model": dict(model),
        "sampling": dict(plan["sampling"]),
        "template_file": plan["template_file"],
        "steps": {},
        "rows": [],
    }
    path, weights = _resolve_model_path(model)
    report["steps"]["weights"] = weights
    if not Path(SERVED_TEMPLATE).is_file():  # pragma: no cover - the image always carries it
        raise RuntimeError(f"served template {SERVED_TEMPLATE} is not in the image")

    server = SETTINGS.get("server")
    if not server:
        raise RuntimeError(
            f"serving settings are not in this image: no {G4_SETTINGS_PATH} or {G4_SETTINGS_REMOTE}"
        )
    log_path = Path("/tmp/vllm.log")
    command = [
        "vllm", "serve", path,
        "--served-model-name", model.get("served_name", SERVED_MODEL_NAME),
        "--port", "8000",
        "--dtype", "bfloat16",
        "--max-model-len", str(int(plan["max_model_len"])),
        "--gpu-memory-utilization", str(server["gpu_memory_utilization"]),
        "--max-num-seqs", str(int(plan["max_num_seqs"])),
        "--chat-template", SERVED_TEMPLATE,
        *server["vllm_args"],
    ]
    process = subprocess.Popen(
        command, stdout=log_path.open("wb"), stderr=subprocess.STDOUT, start_new_session=True
    )
    try:
        ready_at = None
        while time.time() - started < SERVER_STARTUP_BUDGET_SECONDS:
            if process.poll() is not None:
                break
            if _get("/health"):
                ready_at = time.time()
                break
            time.sleep(5)
        report["steps"]["server"] = {
            "ready": ready_at is not None,
            "startup_seconds": round((ready_at or time.time()) - started, 1),
            "command": " ".join(command[3:]),
            "template_file": plan["template_file"],
        }
        if ready_at is None:
            report["status"] = "failed"
            report["reason"] = "vLLM never became healthy"
            report["log_tail"] = _redact("\n".join(log_path.read_text(errors="replace").splitlines()[-80:]))
            return report
        served = _get("/v1/models") or {}
        report["steps"]["server"]["max_model_len"] = next(
            (entry.get("max_model_len") for entry in served.get("data", [])), None
        )

        prompts = plan["prompts"]
        done = {(str(task), int(index)) for task, index in plan.get("done") or []}
        jobs = [job for job in plan["jobs"] if (job["task_id"], int(job["sample_idx"])) not in done]
        serving_name = model.get("served_name", SERVED_MODEL_NAME)
        sampling = plan["sampling"]
        progress = Path(plan["progress_remote"]) if plan.get("progress_remote") else None
        if progress is not None:
            progress.parent.mkdir(parents=True, exist_ok=True)
        written = 0
        rows: list[dict[str, Any]] = []

        def answer(job: Mapping[str, Any]) -> list[dict[str, Any]]:
            body = {
                "model": serving_name,
                "messages": prompts[job["task_id"]],
                "max_tokens": int(sampling["max_tokens"]),
                "temperature": float(sampling["temperature"]),
                "top_p": float(sampling["top_p"]),
                "seed": int(job["seed"]),
                "chat_template_kwargs": {"enable_thinking": bool(sampling["enable_thinking"])},
                "logprobs": True,
                "top_logprobs": 0,
                "return_token_ids": True,
            }
            begun = time.time()
            payload = _post("/v1/chat/completions", body, timeout=3600)
            elapsed = round(time.time() - begun, 2)
            base = {
                "task_id": job["task_id"],
                "sample_idx": int(job["sample_idx"]),
                "seed": int(job["seed"]),
                "model": serving_name,
                "template_file": plan["template_file"],
                "seconds": elapsed,
                # The row's own GPU time is the request's wall time; the session total (startup + every request)
                # is in the report, so the two numbers are never added together by accident.
                "gpu_seconds": elapsed,
                "est_modal_cost_usd": round(elapsed * H200_USD_PER_GPU_SECOND, 6),
                "request": {key: value for key, value in body.items() if key != "messages"},
            }
            if "choices" not in payload:
                return [{**base, "error": payload, "content": "", "finish_reason": None}]
            choice = (payload.get("choices") or [{}])[0]
            message = choice.get("message") or {}
            entries = ((choice.get("logprobs") or {}).get("content") or [])
            return [
                {
                    **base,
                    "content": message.get("content") or "",
                    "reasoning_content": message.get("reasoning_content") or message.get("reasoning") or "",
                    "finish_reason": choice.get("finish_reason"),
                    "prompt_token_ids": payload.get("prompt_token_ids") or choice.get("prompt_token_ids"),
                    "token_ids": choice.get("token_ids"),
                    "tokens": [entry.get("token", "") for entry in entries if isinstance(entry, dict)],
                    "usage": payload.get("usage"),
                }
            ]

        generation_started = time.time()
        concurrency = int(plan.get("concurrency", 32))
        with ThreadPoolExecutor(max_workers=max(1, concurrency)) as pool:
            futures = {pool.submit(answer, job): job for job in jobs}
            for future in as_completed(futures):
                for row in future.result():
                    rows.append(row)
                    if progress is not None:
                        with open(progress, "a", encoding="utf-8") as handle:
                            handle.write(json.dumps(row, ensure_ascii=False) + "\n")
                            handle.flush()
                        written += 1
                        if written % COMMIT_EVERY_ROWS == 0:
                            volume.commit()
        report["steps"]["generation"] = {
            "seconds": round(time.time() - generation_started, 1),
            "jobs": len(jobs),
            "skipped_already_done": len(plan["jobs"]) - len(jobs),
            "concurrency": concurrency,
        }
        if progress is not None:
            volume.commit()
        rows.sort(key=lambda row: (row["task_id"], row["sample_idx"]))
        report["rows"] = rows
        report["status"] = "succeeded" if all(not row.get("error") for row in rows) else "partial"
        return report
    finally:
        _stop(process)
        report["gpu_seconds"] = round(time.time() - started, 1)
        report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
        report["log_tail"] = _redact(
            "\n".join(Path("/tmp/vllm.log").read_text(errors="replace").splitlines()[-10:])
        ) if Path("/tmp/vllm.log").is_file() else ""


def _summarise_capture(rows: Sequence[Mapping[str, Any]], label: str) -> dict[str, Any]:
    """Request health and token capture for one session: what the parity replay needs to exist."""
    errors = [row for row in rows if row.get("error")]
    with_prompt = [row for row in rows if row.get("prompt_token_ids")]
    with_tokens = [row for row in rows if row.get("token_ids")]
    return {
        "label": label,
        "rows": len(rows),
        "request_errors": len(errors),
        "prompt_token_ids": len(with_prompt),
        "token_ids": len(with_tokens),
        "token_strings": sum(1 for row in rows if row.get("tokens")),
        "stop": sum(1 for row in rows if row.get("finish_reason") == "stop"),
        "length": sum(1 for row in rows if row.get("finish_reason") == "length"),
        "empty_content": sum(1 for row in rows if not (row.get("content") or "").strip()),
        "all_rows_carry_token_ids": bool(rows) and len(with_prompt) == len(rows) and len(with_tokens) == len(rows),
        "total_completion_tokens": sum(len(row.get("token_ids") or []) for row in rows),
    }


@app.function(
    image=vllm_image, gpu="H200", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=ROLLOUT_FUNCTION_TIMEOUT, cpu=8,
)
def rollout_batch(plan: dict) -> dict:
    """One batched rollout session: ``len(plan['jobs'])`` completions, then vLLM stops and the container exits."""
    report = _generate(plan, kind="rollout")
    report["capture"] = _summarise_capture(report.get("rows") or [], plan["label"])
    return report


@app.function(
    image=vllm_image, gpu="H200", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=ROLLOUT_FUNCTION_TIMEOUT, cpu=8,
)
def eval_val_3seed(plan: dict) -> dict:
    """The 3-seed ``data/val.jsonl`` session: 18 prompts x seeds 0, 1, 2 at the frozen evaluation settings."""
    report = _generate(plan, kind="val_eval")
    report["capture"] = _summarise_capture(report.get("rows") or [], plan["label"])
    return report


# --- In-container training helpers --------------------------------------------------------------


def _load_metric_line(line: str) -> dict[str, Any] | None:
    """Parse one trainer log line into a metric record, or ``None`` when it is not a step."""
    text = line.strip()
    if not (text.startswith("{") and text.endswith("}")):
        return None
    for parse in (json.loads, ast.literal_eval):
        try:
            candidate = parse(text)
        except (ValueError, SyntaxError):
            continue
        if not isinstance(candidate, dict) or not ("loss" in candidate or "grad_norm" in candidate):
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

    ``Thread`` calls an internal ``_stop`` hook out of ``join``, so neither the halt event nor the join helper may
    take that name: shadowing it raises on the way out of a finished run.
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


def _run_trainer(command: Sequence[str], *, deadline_seconds: float, log_path: Path) -> dict[str, Any]:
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

    Both adapter halves have to be proved moved: an attention-projection delta for the stock-PEFT half and an expert
    delta for the native grouped half.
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
    """The unmerged adapter a ``merge_expert_lora_on_save`` checkpoint keeps in ``resume_adapter/``."""
    adapter = checkpoint / "resume_adapter"
    if not adapter.is_dir():
        return None
    config_path = adapter / "adapter_config.json"
    config: dict[str, Any] = {}
    if config_path.is_file():
        config = json.loads(config_path.read_text(encoding="utf-8"))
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
    if not ckpt_files:
        raise RuntimeError(f"{checkpoint} carries no safetensors shards")
    results: list[dict[str, Any]] = []
    for name in names:
        base_name = _base_key(name, base_map)
        if base_name is None:
            results.append({"tensor": name, "compared": False, "reason": "no base tensor with this name"})
            continue
        with safe_open(str(checkpoint / ckpt_files[name]), framework="pt") as handle:
            trained = handle.get_tensor(name)
        with safe_open(str(base / base_map[base_name]), framework="pt") as handle:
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


def _checkpoint_report(output_dir: Path, label: str, base_snapshot: str) -> dict[str, Any]:
    """What was saved, whether it is a gathered HF checkpoint, and whether its attention and expert weights moved."""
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
        report["gathered_hf_checkpoint"] = False
        return report
    latest = checkpoints[-1]
    files = sorted(path.name for path in latest.iterdir() if path.is_file())
    weight_map, index_metadata = _weight_map(latest)
    report.update(
        {
            "latest": latest.name,
            "latest_path": str(latest),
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
    adapter = _adapter_report(latest)
    report["adapter"] = adapter
    # The merged checkpoint is the 26B model at bf16 plus its config and tokenizer, so half its total_size is its
    # parameter count to within the small non-bf16 leaves; the trainable share is quoted against that estimate.
    base_parameters = int(report.get("total_size_bytes") or 0) // 2
    if adapter and adapter.get("trainable_parameters") and base_parameters:
        report["adapter"]["base_parameters_estimate"] = base_parameters
        report["adapter"]["trainable_fraction"] = round(adapter["trainable_parameters"] / base_parameters, 8)
    base = Path(base_snapshot)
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
        "attention_changed": any(entry.get("changed") and ".self_attn." in entry["tensor"] for entry in deltas),
        "expert_changed": any(entry.get("changed") and ".experts." in entry["tensor"] for entry in deltas),
    }
    return report


def _billed(report: dict[str, Any], started: float) -> dict[str, Any]:
    """Stamp a training report with what it cost, on every path out: a failed run bills the seconds it ran too."""
    report["gpu_seconds"] = round(time.monotonic() - started, 1)
    report["est_usd"] = round(report["gpu_seconds"] * TRAIN_GPU_COUNT * H200_USD_PER_GPU_SECOND, 4)
    return report


@app.function(
    image=training_image, gpu=f"H200:{TRAIN_GPU_COUNT}", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=16,
)
def train_round(plan: dict) -> dict:
    """One Offline GRPO round: write the rendered config, launch ``torchrun``, audit the checkpoint, commit, exit."""
    started = time.monotonic()
    for subdir in ("hf", "hf/datasets", "tmp", "checkpoints", "solbaxbench/data", "solbaxbench/configs", "logs"):
        (Path(VOLUME_PATH) / subdir).mkdir(parents=True, exist_ok=True)

    runtime_path = Path(plan["runtime_config_path"])
    runtime_path.parent.mkdir(parents=True, exist_ok=True)
    runtime_path.write_text(plan["runtime_config_text"], encoding="utf-8")
    dataset_remote = Path(plan["dataset_remote"])
    if not dataset_remote.is_file():
        return _billed({"status": "failed", "reason": f"dataset {dataset_remote} was not staged on the volume"}, started)
    dataset_sha256 = hashlib.sha256(dataset_remote.read_bytes()).hexdigest()
    if dataset_sha256 != plan["dataset_sha256"]:
        return _billed(
            {
                "status": "failed",
                "reason": (
                    f"staged dataset {dataset_remote} hashes to {dataset_sha256}, the host staged "
                    f"{plan['dataset_sha256']}: a stale round would train on the wrong groups"
                ),
            },
            started,
        )
    if not Path(REMOTE_TEMPLATE).is_file():  # pragma: no cover - the image always carries it
        return _billed({"status": "failed", "reason": f"chat template {REMOTE_TEMPLATE} is not in the image"}, started)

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
        "round": plan.get("round"),
        "started_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gpu": f"H200:{TRAIN_GPU_COUNT}",
        "image": TRAINING_IMAGE,
        "model": dict(plan["model"]),
        "mode": plan.get("mode"),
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
        command, deadline_seconds=float(plan["wall_clock_seconds"]), log_path=Path(plan["log_remote"]),
    )
    report["run"] = {key: value for key, value in run.items() if key != "log_tail"}
    report["log_tail"] = run["log_tail"]
    report["checkpoint"] = _checkpoint_report(output_dir, plan["label"], plan["base_snapshot"])
    report["status"] = "succeeded" if run["exit_code"] == 0 and not run["timed_out"] else "failed"
    if report["status"] == "succeeded" and not report["checkpoint"].get("gathered_hf_checkpoint"):
        report["status"] = "failed"
        report["reason"] = "no gathered HF checkpoint was saved"
    volume.commit()
    report = _billed(report, started)
    volume.commit()
    return report


if __name__ == "__main__":  # pragma: no cover - the CLI is `modal run`/the orchestrator
    sys.exit("this module is called by scripts/run_g6_round.py, not run directly")
