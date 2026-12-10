"""MG's paid-GPU runner: Muse Glimmer serving and training, one container per call, nothing resident.

The Meta Cycle needs three kinds of GPU container and nothing else, so this module owns the two images and the
functions that use them:

    rollout_batch / eval_batch      one ``vllm serve`` session on ``H200``, answers a planned job list, stops vLLM
    train_grpo_* / train_sdpo_*     ``torchrun`` on ``H200:4`` (Dense LoRA) or ``B200:4`` (FullFT), with the
                                    ``B200:8`` fallback the MG5 cost lock projects, audits the save
    verify_muse_automodel_reload    stock-transformers reload of a saved checkpoint or adapter, 0 missing/unexpected

The host scripts that call them are ``scripts/run_mg4_glimmer_baselines.py`` (MG4) and, from MG5 on, the training
orchestrators that reuse this module's plans.

Five properties the Meta arms depend on, all of which differ from the Gemma 4 runner beside this file:

1. **Muse Glimmer's turn is two segments.** The model writes ``<|start|>assistant to=self<|message|>…<|eom|>`` for its
   reasoning and then ``<|start|>assistant to=user<|message|>…<|eot|>`` for its answer. Without the reasoning parser the
   ``to=self`` header lands in the content and short turns end before an answer, so vLLM is always started with
   ``--reasoning-parser muse_glimmer`` and the pinned template
   ``jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja``. Both response fields are captured, because a
   Dense rollout that trains only its answer trains half its turn.
2. **The reasoning level is a template variable, not a sampler knob.** ``chat_template_kwargs={"reasoning_effort": …}``
   is what makes the template state ``Reasoning strength: low.`` or ``Reasoning strength: medium.``. It travels in every
   request body and is recorded with the row, so an A/B arm can never be mistaken for the other.
3. **The training image carries our checkout.** The 1.3.0 image's own Halo predates Muse Glimmer and our
   backwards-compatible SDPO patch, so the local ``halo/``, ``scripts/`` and ``jinja-templates/muse-glimmer`` trees are
   overlaid into ``/workspace``, plus this project's ``muse-glimmer-low-offline.jinja``: the same bytes as the
   pinned template with ``low`` as the reasoning default. Neither trainer passes ``reasoning_effort``, so that default
   is what keeps the trainer's rows byte-identical to a ``reasoning_effort="low"`` engine sample.
   ``PYTHONPATH=/workspace`` then resolves both.
4. **Dense means dense.** No expert parallelism, no grouped adapters, no ``merge_expert_lora_on_save``: LoRA targets the
   language model's seven projections by regex and a PEFT save is merged by ``merge_and_unload`` before it is served.
5. **Every step's KL is a first-class metric.** ``_parse_step_metrics`` reads ``kl``, ``kl_loss``,
   ``positive_kl_mean``, ``negative_kl_mean``, ``reference_kl``, ``opd_loss``, ``sft_loss``, ``grad_norm``,
   ``learning_rate``, ``epoch`` and ``step`` off each trainer line, because the MG7 deliverable is the Dense-vs-MoE KL
   comparison and it is only as good as the trajectory that was logged.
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
# The Halo checkout beside solbaxbench: its ``halo/``, ``scripts/`` and Muse Glimmer template are the ones the
# containers run. Override with HALO_CHECKOUT when the checkout lives elsewhere.
HALO_CHECKOUT = Path(os.environ.get("HALO_CHECKOUT") or REPO_ROOT.parent)
GLIMMER_TEMPLATE = HALO_CHECKOUT / "jinja-templates" / "muse-glimmer" / "muse-glimmer-reasoning-effort.jinja"
GLIMMER_TEMPLATE_REL = "jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja"
# The trainer's own arm: the same bytes as the template above with ``low`` as the reasoning default, because neither
# ``offline.py`` nor ``self_distill.py`` passes ``reasoning_effort``. It is the project's file, not the checkout's, so a
# training container carries it beside the pinned template and a Muse Glimmer YAML pins it by this relative path.
GLIMMER_LOW_TEMPLATE = REPO_ROOT / "configs" / "templates" / "muse-glimmer-low-offline.jinja"
GLIMMER_LOW_TEMPLATE_REL = "jinja-templates/muse-glimmer/muse-glimmer-low-offline.jinja"

VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
REMOTE_DATA_ROOT = f"{VOLUME_PATH}/solbaxbench"
REMOTE_TEMPLATE = f"/workspace/{GLIMMER_TEMPLATE_REL}"
REMOTE_LOW_TEMPLATE = f"/workspace/{GLIMMER_LOW_TEMPLATE_REL}"
WORKSPACE = "/workspace"

MODEL_ID = "meta-models/Muse-Glimmer-30B"
MODEL_REVISION = "1297fd7dfeac4598948a5d15886968435c81c2b7"
VLLM_IMAGE = "public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0"
TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:hopper-1.3.0"
BLACKWELL_TRAINING_IMAGE = "public.ecr.aws/whitecircle/halo:blackwell-1.3.0"
SERVED_MODEL_NAME = "muse-glimmer-30b-mg"

# Modal's H200 and B200 on-demand list prices per GPU-second, read the way the G4/G5/G6 runners read theirs, so every
# report in this project is comparable. The B200 arms bill at the B200 rate ($6.25/GPU-hour) and say so in
# ``usd_basis``; the H200 arms keep the H200 rate. Both are a like-for-like GPU-second count, which is what MG5's cost
# lock needs.
H200_USD_PER_GPU_SECOND = 0.001386
B200_USD_PER_GPU_SECOND = 0.001736

SERVER = "http://127.0.0.1:8000"
SERVER_STARTUP_BUDGET_SECONDS = 20 * 60
COMMIT_EVERY_ROWS = 120
ROLLOUT_FUNCTION_TIMEOUT = 4 * 60 * 60
# A 30B FullFT arm stages the policy and, for SDPO, a frozen reference beside it; 30 minutes was enough for a Dense
# LoRA smoke and is not enough to establish that a FullFT save gathers.
TRAIN_FUNCTION_TIMEOUT = 1800
RELOAD_FUNCTION_TIMEOUT = 60 * 60
# A 30B checkpoint loads as bf16 into host RAM before it runs: 128 GiB is what that costs with headroom, which the
# 8-core/16 GiB default does not cover.
RELOAD_MEMORY_MIB = 131072
READ_FUNCTION_TIMEOUT = 10 * 60
DEFAULT_MAX_MODEL_LEN = 16384
DEFAULT_MAX_NUM_SEQS = 32
DEFAULT_REASONING_EFFORT = "medium"
DEFAULT_MAX_TOKENS = 8192

# The trainer entry points, by arm family. Offline GRPO and patched Halo SDPO are the only two trainers MG runs.
TRAINER_SCRIPTS = {
    "grpo": "/workspace/scripts/training/grpo/offline.py",
    "sdpo": "/workspace/scripts/training/distillation/self_distill.py",
}

# Every per-step training/ KL field MG7's Dense-vs-MoE comparison reads.
STEP_METRIC_FIELDS: tuple[str, ...] = (
    "loss",
    "kl",
    "kl_loss",
    "positive_kl_mean",
    "negative_kl_mean",
    "reference_kl",
    "opd_loss",
    "sft_loss",
    "grad_norm",
    "learning_rate",
    "epoch",
    "step",
)

_SECRETS = (
    re.compile(r"hf_[A-Za-z0-9]{20,}"),
    re.compile(r"(?i)(authorization:\s*bearer\s+)\S+"),
    re.compile(r"(?i)(x-api-key:\s*)\S+"),
)

app = modal.App("solbaxbench-mg-runner")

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
    # The template the trainer pins and the server must serve, plus the offline arm the trainers default to: one file,
    # same bytes, on every side.
    .add_local_file(str(GLIMMER_TEMPLATE), REMOTE_TEMPLATE)
    .add_local_file(str(GLIMMER_LOW_TEMPLATE), REMOTE_LOW_TEMPLATE)
)


def _with_halo_overlay(image: modal.Image) -> modal.Image:
    """Overlay our checkout's Halo, training scripts and Muse Glimmer template into ``/workspace``.

    The 1.3.0 training image ships Halo without Muse Glimmer support and without the backwards-compatible SDPO patch, so
    both have to come from the checkout. A missing local tree is skipped rather than raising at import time: every
    function in this module is declared in every image, and an import-time failure would turn one absent directory into
    a crash loop on a function that never needed it.
    """
    for local, remote in (
        (HALO_CHECKOUT / "halo", "/workspace/halo"),
        (HALO_CHECKOUT / "scripts", "/workspace/scripts"),
        (HALO_CHECKOUT / "jinja-templates" / "muse-glimmer", "/workspace/jinja-templates/muse-glimmer"),
    ):
        if local.is_dir():
            image = image.add_local_dir(str(local), remote)
    # The offline arm's template is this project's file, not the checkout's, so it is overlaid by name beside the
    # pinned one. A YAML that names it is refused by ``_train`` on any image that does not carry it.
    if GLIMMER_LOW_TEMPLATE.is_file():
        image = image.add_local_file(str(GLIMMER_LOW_TEMPLATE), REMOTE_LOW_TEMPLATE)
    return image


training_image = _with_halo_overlay(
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
)

blackwell_training_image = _with_halo_overlay(
    modal.Image.from_registry(BLACKWELL_TRAINING_IMAGE)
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
)

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")
staging_image = modal.Image.debian_slim()


# --- Host-side helpers (no GPU, no container) ----------------------------------------------------


def remote_call(function, *args):
    """Call one of this app's functions from a plain host script.

    A script that is not launched with ``modal run`` has to enter an app run before Modal hydrates a function.
    ``scripts/run_mg4_glimmer_baselines.py`` is exactly that script, and every GPU call it makes goes through here.
    """
    with app.run():
        return function.remote(*args)


def volume_relative(remote: str) -> str:
    """A volume path as the container sees it relative to the mount, tolerating either spelling."""
    text = str(remote).strip()
    prefix = f"{VOLUME_PATH}/"
    while text.startswith(prefix):
        text = text[len(prefix):]
    return text.strip("/")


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
    """Write one file into the volume and commit, returning what actually landed."""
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


def render_runtime_config(
    pinned_text: str, overrides: Mapping[str, Any], *, source_name: str, drop_keys: Sequence[str] = ()
) -> tuple[str, dict[str, Any]]:
    """Render the effective Halo YAML: the pinned file with this arm's overrides applied.

    ``drop_keys`` removes the keys an arm genuinely has no value for -- a volume checkpoint has no Hub revision, and a
    SDPO arm has no GRPO ``initial_min_log_prob`` -- rather than writing a YAML ``null`` Halo has to tolerate.
    """
    import yaml

    effective = yaml.safe_load(pinned_text) or {}
    pinned = dict(effective)
    for key in drop_keys:
        effective.pop(key, None)
    effective.update({key: value for key, value in overrides.items()})
    header = (
        f"# Rendered by scripts/modal_mg_runner.py from {source_name} (the host records the pinned file's sha256\n"
        "# beside every run). Every key here is either declared by the pinned file or accepted by Halo's\n"
        "# OfflineGRPOConfig / SelfDistillationConfig and TrainingArguments.\n"
    )
    text = header + yaml.safe_dump(effective, sort_keys=True, default_flow_style=False)
    return text, {"pinned": pinned, "effective": effective, "overrides": dict(overrides), "drop_keys": list(drop_keys)}


# --- In-container serving helpers ----------------------------------------------------------------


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
        f"{SERVER}{path}",
        data=json.dumps(body).encode(),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode())
    except urllib.error.HTTPError as error:
        return {"http_error": error.code, "body": _redact(error.read().decode(errors="replace")[:800])}


def _stop(process: subprocess.Popen) -> None:
    """Terminate vLLM and wait for it, so the container exits with no child still holding the GPU."""
    if process.poll() is not None:
        return
    process.terminate()
    try:
        process.wait(timeout=180)
    except subprocess.TimeoutExpired:  # pragma: no cover - a wedged engine
        process.kill()
        process.wait(timeout=60)


def _resolve_model_path(model: Mapping[str, Any]) -> tuple[str, dict[str, Any], dict[str, Any] | None]:
    """``(path vLLM serves, weights report, lora report or None)`` for a plan's ``model`` block.

    Three kinds, because the Meta arms have three sources of weights:

    ``{"kind": "hub"}``      the pinned Hub revision, resolved out of the volume's HF cache
    ``{"kind": "volume"}``   a full checkpoint a previous arm saved (config.json required)
    ``{"kind": "lora"}``     a base (``base`` block, hub or volume) served with ``--enable-lora`` on an adapter path
    """
    kind = str(model.get("kind", "hub"))
    if kind == "hub":
        from huggingface_hub import snapshot_download

        started = time.time()
        path = snapshot_download(repo_id=model["path"], revision=model["revision"])
        weights = {
            "source": "hub",
            "hub_id": model["path"],
            "requested_revision": model["revision"],
            "path_has_revision": model["revision"] in path,
            "seconds": round(time.time() - started, 1),
        }
        return path, weights, None
    if kind == "volume":
        path = str(model["path"])
        if not (Path(path) / "config.json").is_file():
            raise RuntimeError(f"checkpoint {path} carries no config.json; nothing to serve")
        return path, {"source": "volume", "path": path}, None
    if kind == "lora":
        base = dict(model["base"])
        base_path, weights, _ = _resolve_model_path(base)
        adapter_path = str(model["adapter_path"])
        if not (Path(adapter_path) / "adapter_config.json").is_file():
            raise RuntimeError(f"adapter {adapter_path} carries no adapter_config.json; nothing to serve")
        weights["base"] = dict(base)
        return base_path, weights, {
            "path": adapter_path,
            "served_name": model.get("served_name", SERVED_MODEL_NAME),
            "rank": int(model.get("rank", 64)),
        }
    raise RuntimeError(f"unknown model kind {kind!r}")


def _request_body(plan: Mapping[str, Any], job: Mapping[str, Any], serving_name: str) -> dict[str, Any]:
    """The exact vLLM body for one job: prefix caching, both response fields, tokens and logprobs.

    ``chat_template_kwargs.reasoning_effort`` is the whole A/B: the pinned template reads it before the hub's
    ``reasoning_strength`` and states it as the model's own ``Reasoning strength: <level>.``.
    """
    sampling = plan["sampling"]
    body: dict[str, Any] = {
        "model": serving_name,
        "messages": plan["prompts"][job["task_id"]],
        "max_tokens": int(sampling["max_tokens"]),
        "temperature": float(sampling["temperature"]),
        "top_p": float(sampling["top_p"]),
        "seed": int(job["seed"]),
        "chat_template_kwargs": {"reasoning_effort": str(sampling["reasoning_effort"])},
        "logprobs": True,
        "top_logprobs": 0,
        "return_token_ids": True,
    }
    return body


def _row_from_payload(
    payload: Mapping[str, Any],
    *,
    body: Mapping[str, Any],
    job: Mapping[str, Any],
    plan: Mapping[str, Any],
    serving_name: str,
    elapsed: float,
) -> dict[str, Any]:
    """One rollout row: the answer, the reasoning, the tokens, the usage, and what it cost."""
    sampling = plan["sampling"]
    base: dict[str, Any] = {
        "task_id": job["task_id"],
        "sample_idx": int(job["sample_idx"]),
        "seed": int(job["seed"]),
        "model": serving_name,
        "reasoning_effort": str(sampling["reasoning_effort"]),
        "template_file": plan.get("template_file", GLIMMER_TEMPLATE_REL),
        "seconds": round(elapsed, 2),
        # The row's own GPU time is the request's wall time; the session total (startup + every request) is in the
        # report, so the two numbers are never added together by accident.
        "gpu_seconds": round(elapsed, 2),
        "est_modal_cost_usd": round(elapsed * H200_USD_PER_GPU_SECOND, 6),
        "request": {key: value for key, value in body.items() if key != "messages"},
    }
    if "choices" not in payload:
        return {**base, "error": payload, "content": "", "reasoning_content": "", "finish_reason": None}
    choice = (payload.get("choices") or [{}])[0]
    message = choice.get("message") or {}
    entries = ((choice.get("logprobs") or {}).get("content") or [])
    usage = payload.get("usage") or {}
    details = usage.get("completion_tokens_details") or {}
    return {
        **base,
        "content": message.get("content") or "",
        # ``reasoning`` is the older spelling some engines still return; both are kept, never mixed into content.
        "reasoning_content": message.get("reasoning_content") or message.get("reasoning") or "",
        "content_was_null": message.get("content") is None,
        "finish_reason": choice.get("finish_reason"),
        "prompt_token_ids": payload.get("prompt_token_ids") or choice.get("prompt_token_ids"),
        "token_ids": choice.get("token_ids"),
        "tokens": [entry.get("token", "") for entry in entries if isinstance(entry, dict)],
        "usage": payload.get("usage"),
        "reasoning_tokens": details.get("reasoning_tokens"),
        "completion_tokens": usage.get("completion_tokens"),
    }


def _generate(plan: Mapping[str, Any], *, kind: str) -> dict[str, Any]:
    """Serve one Muse Glimmer model, answer the plan's jobs, stop vLLM, return the rows."""
    started = time.time()
    model = plan["model"]
    sampling = plan["sampling"]
    report: dict[str, Any] = {
        "label": plan["label"],
        "kind": kind,
        "model": dict(model),
        "sampling": dict(sampling),
        "reasoning_effort": str(sampling["reasoning_effort"]),
        "template_file": plan.get("template_file", GLIMMER_TEMPLATE_REL),
        "image": VLLM_IMAGE,
        "steps": {},
        "rows": [],
    }
    path, weights, lora = _resolve_model_path(model)
    report["steps"]["weights"] = weights
    if not Path(REMOTE_TEMPLATE).is_file():  # pragma: no cover - the image always carries it
        raise RuntimeError(f"served template {REMOTE_TEMPLATE} is not in the image")

    serving_name = (lora or {}).get("served_name") or model.get("served_name") or SERVED_MODEL_NAME
    max_model_len = int(plan.get("max_model_len", DEFAULT_MAX_MODEL_LEN))
    max_num_seqs = int(plan.get("max_num_seqs", DEFAULT_MAX_NUM_SEQS))
    command = [
        "vllm", "serve", path,
        "--served-model-name", serving_name,
        "--port", "8000",
        "--dtype", "bfloat16",
        "--max-model-len", str(max_model_len),
        "--max-num-seqs", str(max_num_seqs),
        "--gpu-memory-utilization", str(float(plan.get("gpu_memory_utilization", 0.90))),
        "--enable-prefix-caching",
        # Without the reasoning parser the ``to=self`` header lands in the content and short turns end before an answer.
        "--reasoning-parser", "muse_glimmer",
        "--chat-template", REMOTE_TEMPLATE,
    ]
    if lora:
        command += ["--enable-lora", "--lora-modules", f"{serving_name}={lora['path']}"]
    if plan.get("enable_auto_tool_choice"):
        # Documented alongside the reasoning parser, but no MG arm makes a tool call, so it is opt-in rather than a
        # flag every serving session carries into a code-generation task.
        command += ["--enable-auto-tool-choice", "--tool-call-parser", "muse_glimmer"]

    log_path = Path("/tmp/vllm.log")
    process = subprocess.Popen(
        command, stdout=log_path.open("wb"), stderr=subprocess.STDOUT, start_new_session=True
    )
    report["command"] = " ".join(command[3:])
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
            "reasoning_parser": "muse_glimmer",
            "template_file": REMOTE_TEMPLATE,
            "enable_prefix_caching": True,
            "lora": lora,
        }
        if ready_at is None:
            report["status"] = "failed"
            report["reason"] = "vLLM never became healthy"
            report["log_tail"] = _redact(
                "\n".join(log_path.read_text(errors="replace").splitlines()[-80:])
            ) if log_path.is_file() else ""
            return report
        served = _get("/v1/models") or {}
        report["steps"]["server"]["max_model_len"] = next(
            (entry.get("max_model_len") for entry in served.get("data", [])), None
        )

        prompts = plan["prompts"]
        done = {(str(task), int(index)) for task, index in plan.get("done") or []}
        jobs = [job for job in plan["jobs"] if (job["task_id"], int(job["sample_idx"])) not in done]
        progress = Path(plan["progress_remote"]) if plan.get("progress_remote") else None
        if progress is not None:
            progress.parent.mkdir(parents=True, exist_ok=True)
        written = 0
        rows: list[dict[str, Any]] = []
        lock = threading.Lock()

        def answer(job: Mapping[str, Any]) -> dict[str, Any]:
            body = _request_body(plan, job, serving_name)
            begun = time.time()
            payload = _post("/v1/chat/completions", body, timeout=3600)
            return _row_from_payload(
                payload,
                body=body,
                job=job,
                plan=plan,
                serving_name=serving_name,
                elapsed=time.time() - begun,
            )

        generation_started = time.time()
        concurrency = int(plan.get("concurrency", 16))
        with ThreadPoolExecutor(max_workers=max(1, concurrency)) as pool:
            futures = {pool.submit(answer, job): job for job in jobs}
            for future in as_completed(futures):
                row = future.result()
                rows.append(row)
                if progress is not None:
                    with lock:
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
            "prompts": len(prompts),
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
        report["usd_basis"] = "h200_list_price_per_gpu_second"
        report["log_tail"] = _redact(
            "\n".join(Path("/tmp/vllm.log").read_text(errors="replace").splitlines()[-10:])
        ) if Path("/tmp/vllm.log").is_file() else ""


def _summarise_capture(rows: Sequence[Mapping[str, Any]], label: str) -> dict[str, Any]:
    """Request health and turn capture for one session: what the parity replay and the trainer rows need."""
    errors = [row for row in rows if row.get("error")]
    with_prompt = [row for row in rows if row.get("prompt_token_ids")]
    with_tokens = [row for row in rows if row.get("token_ids")]
    with_reasoning = [row for row in rows if (row.get("reasoning_content") or "").strip()]
    lengths = [len(row.get("token_ids") or []) for row in rows]
    return {
        "label": label,
        "rows": len(rows),
        "request_errors": len(errors),
        "prompt_token_ids": len(with_prompt),
        "token_ids": len(with_tokens),
        "token_strings": sum(1 for row in rows if row.get("tokens")),
        "reasoning_content": len(with_reasoning),
        "empty_content": sum(1 for row in rows if not (row.get("content") or "").strip()),
        "content_was_null": sum(1 for row in rows if row.get("content_was_null")),
        "stop": sum(1 for row in rows if row.get("finish_reason") == "stop"),
        "length": sum(1 for row in rows if row.get("finish_reason") == "length"),
        "reasoning_tokens": sum(int(row.get("reasoning_tokens") or 0) for row in rows),
        "total_completion_tokens": sum(lengths),
        "mean_completion_tokens": round(sum(lengths) / len(lengths), 1) if lengths else 0.0,
        "all_rows_carry_token_ids": bool(rows) and len(with_prompt) == len(rows) and len(with_tokens) == len(rows),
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
def eval_batch(plan: dict) -> dict:
    """The frozen evaluation session: ``val`` and untouched ``heldout`` at seeds 0, 1, 2 in one container."""
    report = _generate(plan, kind="eval")
    report["capture"] = _summarise_capture(report.get("rows") or [], plan["label"])
    return report


# --- In-container training helpers ---------------------------------------------------------------


def _as_number(value: Any) -> Any:
    """A metric value as a float when it is numeric, unchanged otherwise (a label stays a label)."""
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return float(value)
    if isinstance(value, str):
        try:
            return float(value.strip())
        except ValueError:
            return value
    return value


def _parse_step_metrics(line: str) -> dict[str, Any] | None:
    """Every training/KL field of one trainer log line, or ``None`` when the line carries no step metric.

    The trainer logs a dict per optimizer step, sometimes behind a prefix. Both a JSON object and a Python literal are
    accepted, because Halo's trainer prints dicts through ``logging`` and the repr of a float tuple is not always JSON.
    Only :data:`STEP_METRIC_FIELDS` survive, so a line that merely contains a dict (an argparse dump, a config echo)
    reads as no step at all: that is what keeps the KL trajectory free of phantom steps.
    """
    text = (line or "").strip()
    if not text:
        return None
    start, end = text.find("{"), text.rfind("}")
    if start < 0 or end <= start:
        return None
    blob = text[start:end + 1]
    parsed: Any = None
    for parse in (json.loads, ast.literal_eval):
        try:
            parsed = parse(blob)
        except (ValueError, SyntaxError):
            parsed = None
            continue
        if isinstance(parsed, dict):
            break
        parsed = None
    if not isinstance(parsed, dict):
        return None
    _KEY_ALIASES = {
        "positive/kl_mean": "positive_kl_mean",
        "negative/kl_mean": "negative_kl_mean",
        "train/loss": "loss",
        "train/grad_norm": "grad_norm",
    }
    metrics: dict[str, Any] = {}
    for key, value in parsed.items():
        name = _KEY_ALIASES.get(str(key), str(key))
        if name in STEP_METRIC_FIELDS:
            metrics[name] = _as_number(value)
    return metrics or None


class _MemorySampler(threading.Thread):
    """Peak per-device GPU memory while the trainer runs, sampled off ``nvidia-smi``.

    ``Thread`` calls an internal ``_stop`` hook out of ``join``, so neither the halt event nor the join helper may take
    that name: shadowing it raises on the way out of a finished run.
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
            metric = _parse_step_metrics(line)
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
        "metric_series": _metric_series(steps),
        "memory": memory,
    }


def _metric_series(steps: Sequence[Mapping[str, Any]]) -> dict[str, list[float]]:
    """The per-step series MG7's Dense-vs-MoE comparison plots, keyed by metric name."""
    series: dict[str, list[float]] = {}
    for step in steps:
        for key in STEP_METRIC_FIELDS:
            value = step.get(key)
            if isinstance(value, (int, float)) and not isinstance(value, bool):
                series.setdefault(key, []).append(float(value))
    return series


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
    """The base snapshot's name for a checkpoint tensor, tolerating the composite's wrapper prefix."""
    if name in weight_map:
        return name
    for swapped in (
        name.replace("language_model.", ""),
        f"model.language_model.{name[len('model.'):]}" if name.startswith("model.") else name,
    ):
        if swapped != name and swapped in weight_map:
            return swapped
    suffix = name.split(".")
    for candidate in weight_map:
        tail = candidate.split(".")
        if len(tail) >= len(suffix) and tail[-len(suffix):] == suffix:
            return candidate
    return None


def _pick_delta_tensors(weight_map: Mapping[str, str], base_map: Mapping[str, str]) -> list[str]:
    """One attention projection and one MLP projection of the first decoder layers: both halves must be proved moved."""
    keys = sorted(weight_map)
    chosen: list[str] = []
    for needle in (
        ".layers.0.self_attn.q_proj.weight",
        ".layers.0.mlp.down_proj.weight",
        ".layers.1.mlp.down_proj.weight",
    ):
        for name in keys:
            if needle in name and _base_key(name, base_map) is not None and name not in chosen:
                chosen.append(name)
                break
        if len(chosen) >= 2:
            break
    return chosen[:2]


def _adapter_report(checkpoint: Path) -> dict[str, Any] | None:
    """The PEFT adapter a dense LoRA save keeps beside its merged weights."""
    for candidate in (checkpoint / "resume_adapter", checkpoint):
        if (candidate / "adapter_config.json").is_file():
            config = json.loads((candidate / "adapter_config.json").read_text(encoding="utf-8"))
            shards = sorted(candidate.glob("*.safetensors"))
            trainable = 0
            tensors = 0
            if shards:
                from safetensors import safe_open

                for shard in shards:
                    with safe_open(str(shard), framework="pt") as handle:
                        for name in handle.keys():
                            tensors += 1
                            trainable += math.prod(handle.get_slice(name).get_shape())
            return {
                "path": str(candidate),
                "peft_type": config.get("peft_type"),
                "r": config.get("r"),
                "lora_alpha": config.get("lora_alpha"),
                "config": config,
                "tensors": tensors,
                "trainable_parameters": trainable,
            }
    return None


def _delta_norm(checkpoint: Path, base: Path, names: Sequence[str], base_map: Mapping[str, str]) -> list[dict[str, Any]]:
    """``||checkpoint - base||`` and the relative delta for each tensor, in bf16-to-float32 chunks."""
    from safetensors import safe_open

    files, _ = _weight_map(checkpoint)
    if not files:
        raise RuntimeError(f"{checkpoint} carries no safetensors shards")
    results: list[dict[str, Any]] = []
    for name in names:
        base_name = _base_key(name, base_map)
        if base_name is None:
            results.append({"tensor": name, "compared": False, "reason": "no base tensor with this name"})
            continue
        with safe_open(str(checkpoint / files[name]), framework="pt") as handle:
            trained = handle.get_tensor(name)
        with safe_open(str(base / base_map[base_name]), framework="pt") as handle:
            original = handle.get_tensor(base_name)
        if trained.shape != original.shape:
            results.append(
                {"tensor": name, "compared": False,
                 "reason": f"shape {tuple(trained.shape)} vs {tuple(original.shape)}"}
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


def _checkpoint_report(output_dir: Path, label: str, base_snapshot: str | None) -> dict[str, Any]:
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
    report["adapter"] = _adapter_report(latest)
    base = Path(base_snapshot) if base_snapshot else None
    base_map, _ = _weight_map(base) if base and base.is_dir() else ({}, None)
    if not weight_map or not base_map:
        report["weight_delta"] = {
            "compared": False,
            "reason": "no safetensors map on the checkpoint or on the base snapshot",
        }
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
        "mlp_changed": any(entry.get("changed") and ".mlp." in entry["tensor"] for entry in deltas),
    }
    return report


def _billed(
    report: dict[str, Any],
    started: float,
    *,
    gpu_count: int,
    usd_per_second: float,
    usd_basis: str = "h200_list_price_per_gpu_second",
) -> dict[str, Any]:
    """Stamp a training report with what it cost, on every path out: a failed run bills the seconds it ran too."""
    report["gpu_seconds"] = round(time.monotonic() - started, 1)
    report["est_usd"] = round(report["gpu_seconds"] * gpu_count * usd_per_second, 4)
    report["usd_basis"] = usd_basis
    return report


def _missing_chat_template(plan: Mapping[str, Any]) -> str | None:
    """The chat template the plan's rendered YAML names, when the image does not carry it.

    A YAML pins a path inside the container (``jinja-templates/muse-glimmer/…``); the image is what makes that path
    exist. Reading the name off the YAML rather than assuming one template is the difference between a container that
    fails before the model loads and a named file the next build adds.
    """
    import yaml

    try:
        effective = yaml.safe_load(plan["runtime_config_text"]) or {}
    except yaml.YAMLError:  # pragma: no cover - the host renders this YAML with safe_dump
        return None
    named = effective.get("chat_template") if isinstance(effective, dict) else None
    relative = named if isinstance(named, str) and named else REMOTE_TEMPLATE
    path = Path(relative) if relative.startswith("/") else Path(WORKSPACE) / relative
    return None if path.is_file() else str(path)


def _train(
    plan: Mapping[str, Any],
    *,
    gpu_label: str,
    gpu_count: int,
    usd_per_second: float,
    usd_basis: str = "h200_list_price_per_gpu_second",
) -> dict[str, Any]:
    """One training call: write the rendered config, launch ``torchrun``, audit the save, commit, exit.

    The plan keys a host orchestrator supplies, all required unless noted::

        arm                  the MG6 arm id, e.g. ``mg_sdpo_direct_wc_spark``
        train_kind           ``"grpo"`` (offline GRPO) or ``"sdpo"`` (patched Halo self-distillation)
        runtime_config_text  the rendered Halo YAML, from :func:`render_runtime_config`
        runtime_config_path  where to write it inside the container (``/mnt/halo/...``)
        dataset_remote       the Offline GRPO / SDPO JSONL already staged on the volume
        dataset_sha256       its host-side hash, so a stale dataset is refused rather than trained on
        output_dir_remote    the checkpoint directory
        log_remote           where the trainer's log is kept on the volume
        nproc                torchrun's ``--nproc_per_node``
        wall_clock_seconds   the hard deadline handed to ``_run_trainer``
        model                the plan's model block, recorded as-is
        base_snapshot        the base weights, for the weight-delta audit (optional)
        mode / reasoning_effort / config_pinned   recorded as-is (optional)
        fresh                wipe ``output_dir_remote`` first (optional)
    """
    started = time.monotonic()
    # A fresh container mounts the volume at its last commit, so the dataset the host staged a moment ago is only
    # visible after this reload. Without it the check below refuses a dataset that is in fact there.
    volume.reload()
    for subdir in ("hf", "hf/datasets", "tmp", "checkpoints", "solbaxbench/data", "solbaxbench/configs", "logs"):
        (Path(VOLUME_PATH) / subdir).mkdir(parents=True, exist_ok=True)

    arm = str(plan.get("arm", "mg_arm"))
    train_kind = str(plan.get("train_kind", "grpo"))
    if train_kind not in TRAINER_SCRIPTS:
        return _billed(
            {"status": "failed", "arm": arm, "reason": f"unknown train_kind {train_kind!r}"},
            started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis,
        )

    runtime_path = Path(plan["runtime_config_path"])
    runtime_path.parent.mkdir(parents=True, exist_ok=True)
    runtime_path.write_text(plan["runtime_config_text"], encoding="utf-8")
    dataset_remote = Path(plan["dataset_remote"])
    if not dataset_remote.is_file():
        return _billed(
            {"status": "failed", "arm": arm, "reason": f"dataset {dataset_remote} was not staged on the volume"},
            started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis,
        )
    dataset_sha256 = hashlib.sha256(dataset_remote.read_bytes()).hexdigest()
    if dataset_sha256 != plan["dataset_sha256"]:
        return _billed(
            {
                "status": "failed",
                "arm": arm,
                "reason": (
                    f"staged dataset {dataset_remote} hashes to {dataset_sha256}, the host staged "
                    f"{plan['dataset_sha256']}: a stale arm would train on the wrong groups"
                ),
            },
            started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis,
        )
    missing_template = _missing_chat_template(plan)
    if missing_template is not None:  # pragma: no cover - the images carry all of them
        return _billed(
            {"status": "failed", "arm": arm, "reason": f"chat template {missing_template} is not in the image"},
            started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis,
        )
    if not Path(TRAINER_SCRIPTS[train_kind]).is_file():  # pragma: no cover - the overlay always carries it
        return _billed(
            {
                "status": "failed",
                "arm": arm,
                "reason": (
                    f"{TRAINER_SCRIPTS[train_kind]} is not in the image: the local Halo checkout was not overlaid "
                    "into /workspace"
                ),
            },
            started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis,
        )

    output_dir = Path(plan["output_dir_remote"])
    if plan.get("fresh") and output_dir.exists():
        shutil.rmtree(output_dir)
    output_dir.mkdir(parents=True, exist_ok=True)

    dataset_rows = [
        json.loads(line) for line in dataset_remote.read_text(encoding="utf-8").splitlines() if line.strip()
    ]
    report: dict[str, Any] = {
        "status": "running",
        "arm": arm,
        "train_kind": train_kind,
        "label": plan.get("label", arm),
        "started_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "gpu": gpu_label,
        "image": TRAINING_IMAGE if gpu_label.startswith("H200") else BLACKWELL_TRAINING_IMAGE,
        "model": dict(plan["model"]),
        "mode": plan.get("mode"),
        "reasoning_effort": plan.get("reasoning_effort"),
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
            "overrides": plan.get("runtime_config_overrides"),
            "text": plan["runtime_config_text"],
        },
        "output_dir": str(output_dir),
    }

    command = [
        "torchrun", f"--nproc_per_node={plan['nproc']}", TRAINER_SCRIPTS[train_kind], str(runtime_path),
    ]
    report["command"] = " ".join(command)
    run = _run_trainer(
        command, deadline_seconds=float(plan["wall_clock_seconds"]), log_path=Path(plan["log_remote"]),
    )
    report["run"] = {key: value for key, value in run.items() if key != "log_tail"}
    report["log_tail"] = run["log_tail"]
    report["checkpoint"] = _checkpoint_report(output_dir, arm, plan.get("base_snapshot"))
    report["status"] = "succeeded" if run["exit_code"] == 0 and not run["timed_out"] else "failed"
    if report["status"] == "succeeded" and not report["checkpoint"].get("gathered_hf_checkpoint"):
        report["status"] = "failed"
        report["reason"] = "no gathered HF checkpoint or adapter was saved"
    volume.commit()
    _billed(report, started, gpu_count=gpu_count, usd_per_second=usd_per_second, usd_basis=usd_basis)
    volume.commit()
    return report


# A 30B FullFT arm is the shape that needs the host memory: four ranks stage the policy, and SDPO stages a frozen
# reference beside it. 320 GiB is what ``modal_g6_sdpo.py`` runs the same 26B/30B class of job with, and 32 cores cover
# the four ranks' dataloader and the gathered-save copy.
TRAIN_CPU = 32
TRAIN_MEMORY_MIB = 327680
WIDE_TRAIN_CPU = 48
WIDE_TRAIN_MEMORY_MIB = 491520


@app.function(
    image=training_image, gpu="H200:4", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=TRAIN_CPU, memory=TRAIN_MEMORY_MIB,
)
def train_grpo_h200x4(plan: dict) -> dict:
    """Offline GRPO on ``H200:4``: the Dense LoRA arm's training path."""
    return _train(plan, gpu_label="H200:4", gpu_count=4, usd_per_second=H200_USD_PER_GPU_SECOND)


@app.function(
    image=training_image, gpu="H200:4", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=TRAIN_CPU, memory=TRAIN_MEMORY_MIB,
)
def train_sdpo_h200x4(plan: dict) -> dict:
    """Patched Halo SDPO on ``H200:4``: the same rows, the frozen reference as teacher anchor."""
    return _train(plan, gpu_label="H200:4", gpu_count=4, usd_per_second=H200_USD_PER_GPU_SECOND)


@app.function(
    image=blackwell_training_image, gpu="B200:4", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=TRAIN_CPU, memory=TRAIN_MEMORY_MIB,
)
def train_grpo_b200x4(plan: dict) -> dict:
    """Offline GRPO on ``B200:4``: the FullFT arm's feasibility and comparison path."""
    return _train(
        plan, gpu_label="B200:4", gpu_count=4,
        usd_per_second=B200_USD_PER_GPU_SECOND, usd_basis="b200_list_price_per_gpu_second",
    )


@app.function(
    image=blackwell_training_image, gpu="B200:4", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=TRAIN_CPU, memory=TRAIN_MEMORY_MIB,
)
def train_sdpo_b200x4(plan: dict) -> dict:
    """Patched Halo SDPO on ``B200:4``, matched to :func:`train_grpo_b200x4`'s rows and rounds."""
    return _train(
        plan, gpu_label="B200:4", gpu_count=4,
        usd_per_second=B200_USD_PER_GPU_SECOND, usd_basis="b200_list_price_per_gpu_second",
    )


@app.function(
    image=blackwell_training_image, gpu="B200:8", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=WIDE_TRAIN_CPU, memory=WIDE_TRAIN_MEMORY_MIB,
)
def train_grpo_b200x8(plan: dict) -> dict:
    """Offline GRPO on ``B200:8``: the fallback shape, when ``B200:4`` cannot hold the FullFT arm."""
    return _train(
        plan, gpu_label="B200:8", gpu_count=8,
        usd_per_second=B200_USD_PER_GPU_SECOND, usd_basis="b200_list_price_per_gpu_second",
    )


@app.function(
    image=blackwell_training_image, gpu="B200:8", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=TRAIN_FUNCTION_TIMEOUT, cpu=WIDE_TRAIN_CPU, memory=WIDE_TRAIN_MEMORY_MIB,
)
def train_sdpo_b200x8(plan: dict) -> dict:
    """Patched Halo SDPO on ``B200:8``: the same fallback shape, rows matched to the GRPO arm above."""
    return _train(
        plan, gpu_label="B200:8", gpu_count=8,
        usd_per_second=B200_USD_PER_GPU_SECOND, usd_basis="b200_list_price_per_gpu_second",
    )


# --- Reload verification -------------------------------------------------------------------------


@app.function(
    image=training_image, gpu="H200", volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
    timeout=RELOAD_FUNCTION_TIMEOUT, cpu=8, memory=RELOAD_MEMORY_MIB,
)
def verify_muse_automodel_reload(checkpoint_path: str, is_lora: bool = False, base_path: str | None = None) -> dict:
    """Load a saved Muse Glimmer checkpoint (or adapter) in stock transformers and prove it is whole.

    A full save must load as ``MuseGlimmerForConditionalGeneration`` with no missing and no unexpected key; a LoRA save
    must load its adapter through PEFT and merge into the same class, which is the only shape vLLM or anyone else can
    serve. A forward over a short row proves the weights run, not just that the files parse.
    """
    started = time.monotonic()
    # The volume mounts at its last commit; a checkpoint a training call saved seconds ago is only visible after this.
    volume.reload()
    report: dict[str, Any] = {
        "checkpoint": checkpoint_path,
        "is_lora": bool(is_lora),
        "status": "running",
        "expected_architecture": "MuseGlimmerForConditionalGeneration",
        "volume_reloaded": True,
    }
    try:
        checkpoint = Path(checkpoint_path)
        if not checkpoint.exists():
            report["status"] = "failed"
            report["reason"] = f"{checkpoint} does not exist on the volume"
            return report
        from transformers import AutoTokenizer
        from transformers.models.muse_glimmer.modeling_muse_glimmer import MuseGlimmerForConditionalGeneration

        if is_lora:
            adapter = checkpoint / "resume_adapter"
            if not (adapter / "adapter_config.json").is_file():
                adapter = checkpoint
            if not (adapter / "adapter_config.json").is_file():
                report["status"] = "failed"
                report["reason"] = f"no adapter_config.json under {checkpoint} or its resume_adapter/"
                return report
            base = base_path or _resolve_model_path(
                {"kind": "hub", "path": MODEL_ID, "revision": MODEL_REVISION}
            )[0]
            from peft import PeftModel

            base_model, base_info = MuseGlimmerForConditionalGeneration.from_pretrained(
                base, output_loading_info=True, dtype="bfloat16", low_cpu_mem_usage=True,
            )
            peft_model = PeftModel.from_pretrained(base_model, str(adapter))
            model = peft_model.merge_and_unload()
            loading = base_info
            report["adapter"] = str(adapter)
            report["base"] = str(base)
        else:
            model, loading = MuseGlimmerForConditionalGeneration.from_pretrained(
                str(checkpoint), output_loading_info=True, dtype="bfloat16", low_cpu_mem_usage=True,
            )
        model.eval()
        report["architecture"] = type(model).__name__
        report["missing_keys"] = len(loading.get("missing_keys") or [])
        report["unexpected_keys"] = len(loading.get("unexpected_keys") or [])
        report["mismatched_keys"] = len(loading.get("mismatched_keys") or [])
        report["loading_errors"] = list(loading.get("error_msgs") or [])[:5]
        report["parameter_count"] = sum(parameter.numel() for parameter in model.parameters())
        tokenizer_source = checkpoint if (checkpoint / "tokenizer_config.json").is_file() else (
            base_path if base_path else MODEL_ID
        )
        tokenizer = AutoTokenizer.from_pretrained(str(tokenizer_source))
        batch = tokenizer("pragma solidity ^0.8.24;", return_tensors="pt")
        import torch

        with torch.no_grad():
            outputs = model(**batch)
        report["forward_smoke"] = {
            "input_tokens": int(batch["input_ids"].shape[-1]),
            "logits_shape": list(outputs.logits.shape),
            "logits_finite": bool(torch.isfinite(outputs.logits).all()),
        }
        report["status"] = "verified" if (
            report["architecture"] == "MuseGlimmerForConditionalGeneration"
            and report["missing_keys"] == 0
            and report["unexpected_keys"] == 0
            and report["forward_smoke"]["logits_finite"]
        ) else "failed"
        return report
    finally:
        report["gpu_seconds"] = round(time.monotonic() - started, 1)
        report["est_usd"] = round(report["gpu_seconds"] * H200_USD_PER_GPU_SECOND, 4)
        report["usd_basis"] = "h200_list_price_per_gpu_second"


if __name__ == "__main__":  # pragma: no cover - the CLI is the host orchestrator
    sys.exit("this module is called by the MG host scripts, not run directly")
