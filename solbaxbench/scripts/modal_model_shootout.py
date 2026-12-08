"""Zero-shot four-model Solidity security shootout on Modal (one H200 per model).

Each model runs in its own Modal function call: the container pulls the pinned
Hub snapshot into the ``halo-runs`` Volume, starts ``vllm serve`` on
127.0.0.1:8000, sends the frozen 42-prompt slice, commits nothing but logs and
results, and exits so billing stops at the second. The prompts come from
``eval_results/shootout/shootout_tasks.jsonl`` so every model sees identical
messages in identical order.
"""

from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request

import modal

REPO_ROOT = Path(__file__).resolve().parents[1]
SHOOTOUT_DIR = REPO_ROOT / "eval_results" / "shootout"
MUSE_TEMPLATE = Path(
    "/root/experiments/halo-private/jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja"
)
GPT_OSS_TEMPLATE = Path("/root/experiments/halo-private/jinja-templates/gpt-oss/gpt-oss-harmony.jinja")
IMAGE_URI = "public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0"
GPU = "H200"
GPU_USD_PER_SECOND = 4.99 / 3600
SECRET_NAME = "solbaxbench-hf"
VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
STARTUP_BUDGET_SECONDS = 12 * 60
FUNCTION_BUDGET_SECONDS = 20 * 60
SERVER = "http://127.0.0.1:8000"

MODELS: list[dict] = [
    {
        "slug": "gemma4-26b",
        "track": "ft-gemma",
        "hf_id": "google/gemma-4-26B-A4B-it",
        "revision": "4d7ae4984b7db7de8f8457170b3f1a419ee76d52",
        "max_model_len": 12288,
        "dtype": "bfloat16",
        "variants": [
            {
                "label": "reasoning-parser-gemma4",
                "args": ["--reasoning-parser", "gemma4", "--moe-backend", "triton", "--enable-prefix-caching"],
            },
            {
                "label": "trust-remote-code-fallback",
                "args": ["--trust-remote-code", "--moe-backend", "triton", "--enable-prefix-caching"],
            },
        ],
    },
    {
        "slug": "gpt-oss-20b",
        "track": "ft-gpt-oss",
        "hf_id": "unsloth/gpt-oss-20b-BF16",
        "revision": "5a6fe4c0c1a86147cb9dc1bb99486e61d12a3c9e",
        "max_model_len": 12288,
        "dtype": "bfloat16",
        "variants": [
            {
                "label": "openai-gptoss-parser-plugin",
                "args": [
                    "--reasoning-parser-plugin",
                    "/opt/gpt_oss_reasoning_parser.py",
                    "--reasoning-parser",
                    "openai_gptoss",
                    "--chat-template",
                    "/opt/templates/gpt-oss-harmony.jinja",
                    "--moe-backend",
                    "triton",
                    "--enable-prefix-caching",
                ],
            },
            {
                "label": "no-reasoning-parser",
                "args": ["--moe-backend", "triton", "--enable-prefix-caching"],
            },
        ],
    },
    {
        "slug": "devstral-24b",
        "track": "ft-mistral",
        "hf_id": "mistralai/Devstral-Small-2-24B-Instruct-2512",
        "revision": "d9ff3a2e073c5593f4d4fef4513eb067e862839f",
        "max_model_len": 8192,
        "dtype": "bfloat16",
        "variants": [
            {
                "label": "config-format-mistral",
                "args": ["--config-format", "mistral", "--enable-prefix-caching"],
            },
            {
                "label": "config-format-hf",
                "args": [
                    "--config-format",
                    "hf",
                    "--load-format",
                    "hf",
                    "--tokenizer-mode",
                    "hf",
                    "--enable-prefix-caching",
                ],
            },
        ],
    },
    {
        "slug": "muse-glimmer-30b",
        "track": "ft-meta",
        "hf_id": "meta-models/Muse-Glimmer-30B",
        "revision": "1297fd7dfeac4598948a5d15886968435c81c2b7",
        "max_model_len": 12288,
        "dtype": "bfloat16",
        "variants": [
            {
                "label": "muse-glimmer-template",
                "args": [
                    "--reasoning-parser",
                    "muse_glimmer",
                    "--chat-template",
                    "/opt/templates/muse-glimmer-reasoning-effort.jinja",
                    "--enable-prefix-caching",
                ],
            },
            {
                "label": "hub-template-fallback",
                "args": ["--enable-prefix-caching"],
            },
        ],
    },
]

app = modal.App("solbaxbench-model-shootout")

# The Halo vLLM image keeps Python 3.12 in /usr/bin only, so Modal cannot detect it from a
# registry image. Symlink it into /usr/local/bin, then install the Modal client into the
# image's own Python so Modal runs on Halo's PYTHONPATH and its vLLM patches still load.
vllm_image = (
    modal.Image.from_registry(IMAGE_URI)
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
            "VLLM_LOGGING_LEVEL": "INFO",
        }
    )
    .add_local_file(str(MUSE_TEMPLATE), "/opt/templates/muse-glimmer-reasoning-effort.jinja")
    .add_local_file(str(GPT_OSS_TEMPLATE), "/opt/templates/gpt-oss-harmony.jinja")
)

volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name(SECRET_NAME)

_SECRET_PATTERNS = (
    re.compile(r"hf_[A-Za-z0-9]{20,}"),
    re.compile(r"(?i)(authorization:\s*bearer\s+)\S+"),
    re.compile(r"\b(mk-|sk-)[A-Za-z0-9_-]{16,}"),
)


def redact(text: str) -> str:
    """Strip anything that looks like a credential before it leaves the container."""
    for pattern in _SECRET_PATTERNS:
        text = pattern.sub("<redacted>", text)
    return text


def _post(path: str, body: dict, timeout: float) -> dict:
    request = urllib.request.Request(
        f"{SERVER}{path}",
        data=json.dumps(body).encode("utf-8"),
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def _health(timeout: float = 5.0) -> bool:
    try:
        with urllib.request.urlopen(f"{SERVER}/health", timeout=timeout) as response:
            return response.status == 200
    except (urllib.error.URLError, OSError, TimeoutError):
        return False


def _log_tail(path: Path, lines: int = 60) -> str:
    try:
        text = path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""
    return redact("\n".join(text.splitlines()[-lines:]))


def _start_server(cfg: dict, args: list[str], model_path: str, log_path: Path) -> subprocess.Popen:
    command = [
        "vllm",
        "serve",
        model_path,
        "--served-model-name",
        cfg["slug"],
        "--port",
        "8000",
        "--dtype",
        cfg["dtype"],
        "--max-model-len",
        str(cfg["max_model_len"]),
        "--gpu-memory-utilization",
        "0.90",
        "--max-num-seqs",
        "32",
        *args,
    ]
    handle = log_path.open("ab")
    handle.write(("\n$ " + " ".join(command) + "\n").encode("utf-8"))
    handle.flush()
    return subprocess.Popen(
        command,
        stdout=handle,
        stderr=subprocess.STDOUT,
        stdin=subprocess.DEVNULL,
        start_new_session=True,
    )


def _serve(cfg: dict, variant: dict, model_path: str, log_path: Path, deadline: float) -> tuple[subprocess.Popen, list[str], float, list[str]]:
    """Start vllm, dropping optional flags this engine build refuses, and wait for /health."""
    args = list(variant["args"])
    dropped: list[str] = []
    for _ in range(6):
        process = _start_server(cfg, args, model_path, log_path)
        try:
            return process, args, _await_ready(process, deadline), dropped
        except RuntimeError:
            _stop_server(process)
            tail = _log_tail(log_path, 40)
            unknown = [
                flag
                for flag in re.findall(r"unrecognized arguments: (.+)", tail.splitlines()[-1] if tail else "")
                for flag in flag.split()
                if flag.startswith("--") and flag in args
            ]
            if not unknown:
                raise
            for flag in unknown:
                args.remove(flag)
                dropped.append(flag)
    raise RuntimeError(f"vllm serve still refused its flags after dropping {dropped}")


def _await_ready(process: subprocess.Popen, deadline: float) -> float:
    started = time.time()
    while time.time() < deadline:
        if process.poll() is not None:
            raise RuntimeError(f"vllm serve exited with code {process.returncode} before answering /health")
        if _health():
            return time.time() - started
        time.sleep(5)
    raise RuntimeError("vllm serve did not answer /health inside the startup budget")


def _stop_server(process: subprocess.Popen) -> None:
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, 15)
    except ProcessLookupError:
        return
    try:
        process.wait(timeout=45)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(process.pid, 9)
        except ProcessLookupError:
            pass


def _token_budget(cfg: dict, messages: list[dict], max_tokens: int) -> tuple[int, int | None]:
    """Return (allowed completion tokens, prompt token count) for one prompt."""
    prompt_tokens = None
    try:
        counted = _post("/tokenize", {"model": cfg["slug"], "messages": messages}, timeout=120)
        prompt_tokens = int(counted["count"])
    except (urllib.error.URLError, OSError, KeyError, ValueError, TypeError, TimeoutError):
        prompt_tokens = None
    if prompt_tokens is None:
        prompt_tokens = sum(len(message["content"]) for message in messages) // 4
    allowance = cfg["max_model_len"] - prompt_tokens - 64
    return max(512, min(max_tokens, allowance)), prompt_tokens


def _count_tokens(cfg: dict, text: str) -> int | None:
    """Tokenize a returned completion so code and reasoning tokens can be told apart."""
    if not text.strip():
        return 0
    try:
        counted = _post("/tokenize", {"model": cfg["slug"], "prompt": text}, timeout=120)
        return int(counted["count"])
    except (urllib.error.URLError, OSError, KeyError, ValueError, TypeError, TimeoutError):
        return None


def _generate_one(cfg: dict, task: dict, max_tokens: int, sampling: dict, retries: int = 2) -> dict:
    started = time.time()
    budget, prompt_tokens = _token_budget(cfg, task["prompt"], max_tokens)
    body = {
        "model": cfg["slug"],
        "messages": task["prompt"],
        "temperature": sampling["temperature"],
        "top_p": sampling["top_p"],
        "seed": sampling["seed"],
        "max_tokens": budget,
    }
    record = {
        "index": task["index"],
        "task_id": task["task_id"],
        "split": task["split"],
        "archetype": task["archetype"],
        "vuln_class": task["vuln_class"],
        "prompt_sha256": task["prompt_sha256"],
        "requested_max_tokens": max_tokens,
        "max_tokens_used": budget,
        "prompt_tokens_counted": prompt_tokens,
        "temperature": sampling["temperature"],
        "top_p": sampling["top_p"],
        "seed": sampling["seed"],
    }
    last_error = None
    for attempt in range(retries + 1):
        attempt_started = time.time()
        try:
            payload = _post("/v1/chat/completions", body, timeout=1800)
            choice = payload["choices"][0]
            message = choice.get("message", {})
            usage = payload.get("usage", {}) or {}
            record.update(
                {
                    "ok": True,
                    "attempts": attempt + 1,
                    "seconds": round(time.time() - attempt_started, 3),
                    "content": message.get("content") or "",
                    "reasoning_content": message.get("reasoning_content") or "",
                    "finish_reason": choice.get("finish_reason"),
                    "usage": {
                        "prompt_tokens": usage.get("prompt_tokens"),
                        "completion_tokens": usage.get("completion_tokens"),
                        "total_tokens": usage.get("total_tokens"),
                    },
                }
            )
            record["seconds_total"] = round(time.time() - started, 3)
            return record
        except Exception as error:  # noqa: BLE001 - every transport error is an invalid episode
            last_error = f"{type(error).__name__}: {error}"
            time.sleep(3 * (attempt + 1))
    record.update(
        {
            "ok": False,
            "seconds": round(time.time() - started, 3),
            "seconds_total": round(time.time() - started, 3),
            "content": "",
            "reasoning_content": "",
            "finish_reason": None,
            "usage": {},
            "error": last_error,
        }
    )
    return record


@app.function(
    image=vllm_image,
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=15 * 60,
    cpu=4,
)
def selfcheck() -> dict:
    """Check the Halo vLLM image and Hub access on CPU before any GPU second is billed."""
    import shutil

    from huggingface_hub import HfApi

    checks: dict = {"python": sys.version.split()[0]}
    version = subprocess.run(["vllm", "--version"], capture_output=True, text=True, check=False)
    checks["vllm_version"] = (version.stdout or version.stderr).strip().splitlines()[-1]
    help_text = subprocess.run(
        ["vllm", "serve", "--help"], capture_output=True, text=True, check=False
    )
    serve_help = help_text.stdout
    checks["serve_help_on_cpu"] = bool(serve_help)
    if serve_help:
        checks["reasoning_parser_plugin_flag"] = "--reasoning-parser-plugin" in serve_help
        checks["config_format_flag"] = "--config-format" in serve_help
    else:
        checks["serve_help_on_cpu_note"] = "vllm needs a GPU to print --help; flags are checked on the H200 run"
    checks["baked_parsers"] = {
        str(path): Path(path).is_file()
        for path in (
            "/opt/gpt_oss_reasoning_parser.py",
            "/opt/gpt_oss_text_tool_parser.py",
            "/opt/templates/muse-glimmer-reasoning-effort.jinja",
        )
    }
    checks["pythonpath"] = os.environ.get("PYTHONPATH", "")
    checks["volume_mount"] = Path(VOLUME_PATH).is_dir()
    checks["volume_free_gb"] = round(shutil.disk_usage(VOLUME_PATH).free / 1e9, 1)
    try:
        identity = HfApi().whoami()
        checks["hf_authenticated"] = bool(identity.get("name"))
        checks["hf_user"] = identity.get("name")
    except Exception as error:  # noqa: BLE001 - report, never echo the token
        checks["hf_authenticated"] = False
        checks["hf_error"] = redact(str(error))
    return checks


@app.function(
    image=vllm_image,
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=60 * 60,
    cpu=8,
)
def fetch_model(cfg: dict) -> dict:
    """Pull one pinned snapshot onto the shared Volume so GPU time is only load plus decode."""
    from huggingface_hub import snapshot_download

    started = time.time()
    path = snapshot_download(repo_id=cfg["hf_id"], revision=cfg["revision"], max_workers=16)
    volume.commit()
    return {
        "slug": cfg["slug"],
        "hf_id": cfg["hf_id"],
        "revision": cfg["revision"],
        "path": path,
        "fetch_seconds": round(time.time() - started, 3),
    }


@app.function(
    image=vllm_image,
    gpu=GPU,
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    timeout=FUNCTION_BUDGET_SECONDS + 5 * 60,
    cpu=8,
)
def run_model_shootout(cfg: dict, tasks: list[dict], max_tokens: int, concurrency: int, sampling: dict) -> dict:
    """Serve one model on the H200, answer all 42 prompts, then stop billing."""
    function_started = time.time()
    deadline = function_started + FUNCTION_BUDGET_SECONDS
    out_dir = Path(VOLUME_PATH) / "solbaxbench" / "shootout" / cfg["slug"]
    out_dir.mkdir(parents=True, exist_ok=True)
    log_path = out_dir / "vllm.log"

    from huggingface_hub import snapshot_download

    fetch_started = time.time()
    model_path = snapshot_download(repo_id=cfg["hf_id"], revision=cfg["revision"], max_workers=16)
    fetch_seconds = time.time() - fetch_started

    result: dict = {
        "slug": cfg["slug"],
        "track": cfg["track"],
        "hf_id": cfg["hf_id"],
        "revision": cfg["revision"],
        "model_path": model_path,
        "max_model_len": cfg["max_model_len"],
        "dtype": cfg["dtype"],
        "concurrency": concurrency,
        "timings": {"fetch_seconds": round(fetch_seconds, 3)},
        "results": [],
    }

    for variant in cfg["variants"]:
        try:
            process, args, startup_seconds, dropped = _serve(
                cfg, variant, model_path, log_path, min(deadline, time.time() + STARTUP_BUDGET_SECONDS)
            )
        except RuntimeError as error:
            result["results"] = []
            result["timings"]["startup_seconds"] = None
            result.setdefault("attempts", []).append(
                {
                    "variant": variant["label"],
                    "args": variant["args"],
                    "error": str(error),
                    "log_tail": _log_tail(log_path),
                }
            )
            continue

        generation_started = time.time()
        with ThreadPoolExecutor(max_workers=concurrency) as pool:
            records = list(
                pool.map(lambda task: _generate_one(cfg, task, max_tokens, sampling), tasks)
            )
        generation_seconds = time.time() - generation_started
        for record in records:
            content_tokens = _count_tokens(cfg, record.get("content") or "")
            record["content_tokens"] = content_tokens
            completion_tokens = (record.get("usage") or {}).get("completion_tokens")
            if content_tokens is not None and completion_tokens is not None:
                record["reasoning_tokens"] = max(0, completion_tokens - content_tokens)
        _stop_server(process)
        result.update(
            {
                "variant": variant["label"],
                "vllm_args": [arg for arg in args if not arg.startswith("/")],
                "dropped_flags": dropped,
                "results": records,
                "timings": {
                    "fetch_seconds": round(fetch_seconds, 3),
                    "startup_seconds": round(startup_seconds, 3),
                    "generation_seconds": round(generation_seconds, 3),
                },
            }
        )
        break

    (out_dir / "results.json").write_text(
        json.dumps({k: v for k, v in result.items() if k != "results"}, indent=2), encoding="utf-8"
    )
    volume.commit()
    result["timings"]["function_seconds"] = round(time.time() - function_started, 3)
    result["timings"]["gpu_seconds_billed"] = result["timings"]["function_seconds"]
    result["est_modal_cost_usd"] = round(result["timings"]["function_seconds"] * GPU_USD_PER_SECOND, 4)
    result["log_tail"] = _log_tail(log_path, 25)
    return result


def _load_tasks() -> list[dict]:
    path = SHOOTOUT_DIR / "shootout_tasks.jsonl"
    if not path.is_file():
        raise SystemExit(f"missing frozen slice: {path} (run scripts/build_shootout_slice.py)")
    tasks = [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]
    if len(tasks) != 42:
        raise SystemExit(f"frozen slice holds {len(tasks)} tasks, expected 42")
    if any(task["split"] not in {"train", "val"} for task in tasks):
        raise SystemExit("frozen slice must hold only train and val tasks")
    return tasks


def _select(models: str) -> list[dict]:
    if not models:
        return MODELS
    wanted = {slug.strip() for slug in models.split(",") if slug.strip()}
    selected = [cfg for cfg in MODELS if cfg["slug"] in wanted]
    missing = wanted - {cfg["slug"] for cfg in selected}
    if missing:
        raise SystemExit(f"unknown model slugs: {sorted(missing)}")
    return selected


def _prefetch(selected: list[dict]) -> None:
    for cfg in selected:
        fetched = fetch_model.remote(cfg)
        print(f"[fetch] {fetched['slug']} {fetched['fetch_seconds']:.0f}s -> {fetched['path']}", flush=True)


@app.local_entrypoint()
def prefetch(models: str = "") -> None:
    """Warm the shared Volume with the pinned snapshots so GPU time is load plus decode only."""
    _prefetch(_select(models))


def _write_jsonl(path: Path, rows: list[dict]) -> None:
    payload = "".join(json.dumps(row, sort_keys=True) + "\n" for row in rows)
    path.write_text(payload, encoding="utf-8")


@app.local_entrypoint()
def diagnose() -> None:
    """Print the CPU-only image and Hub checks (``modal run scripts/modal_model_shootout.py::diagnose``)."""
    print(json.dumps(selfcheck.remote(), indent=2, sort_keys=True))


@app.local_entrypoint()
def main(
    models: str = "",
    max_tokens: int = 8192,
    concurrency: int = 16,
    prefetch: bool = True,
    max_usd: float = 6.0,
) -> None:
    tasks = _load_tasks()
    sampling = {"temperature": 0.6, "top_p": 0.95, "seed": 0}
    selected = _select(models)
    SHOOTOUT_DIR.mkdir(parents=True, exist_ok=True)

    if prefetch:
        _prefetch(selected)

    receipt_path = SHOOTOUT_DIR / "modal_run_receipt.json"
    receipt = json.loads(receipt_path.read_text(encoding="utf-8")) if receipt_path.is_file() else {"models": {}}
    spent = 0.0
    for cfg in selected:
        if spent >= max_usd:
            print(f"[stop] spend cap {max_usd:.2f} USD reached before {cfg['slug']}", flush=True)
            break
        print(f"[run] {cfg['slug']} ({cfg['hf_id']} @ {cfg['revision']})", flush=True)
        payload = run_model_shootout.remote(cfg, tasks, max_tokens, concurrency, sampling)
        _write_jsonl(SHOOTOUT_DIR / f"{cfg['slug']}_raw.jsonl", payload["results"])
        meta = {key: value for key, value in payload.items() if key != "results"}
        (SHOOTOUT_DIR / f"{cfg['slug']}_run.json").write_text(
            json.dumps(meta, indent=2, sort_keys=True) + "\n", encoding="utf-8"
        )
        spent += payload.get("est_modal_cost_usd", 0.0)
        if not payload["results"]:
            print(f"[fail] {cfg['slug']} served no variant; attempts follow", flush=True)
            for attempt in payload.get("attempts", []):
                print(json.dumps(attempt, indent=2)[:4000], flush=True)
        receipt["models"][cfg["slug"]] = {
            "hf_id": cfg["hf_id"],
            "revision": cfg["revision"],
            "variant": payload.get("variant"),
            "vllm_args": payload.get("vllm_args"),
            "timings": payload["timings"],
            "gpu": GPU,
            "gpu_usd_per_hour": 4.99,
            "est_modal_cost_usd": payload.get("est_modal_cost_usd"),
            "ok_responses": sum(1 for row in payload["results"] if row.get("ok")),
            "failed_responses": sum(1 for row in payload["results"] if not row.get("ok")),
        }
        receipt["max_tokens"] = max_tokens
        receipt["concurrency"] = concurrency
        receipt["sampling"] = sampling
        receipt["total_est_modal_cost_usd"] = round(
            sum(entry.get("est_modal_cost_usd", 0.0) for entry in receipt["models"].values()), 4
        )
        receipt_path.write_text(json.dumps(receipt, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        print(
            f"[done] {cfg['slug']} ok={receipt['models'][cfg['slug']]['ok_responses']}/42 "
            f"gpu={payload['timings']['gpu_seconds_billed']:.0f}s "
            f"${payload.get('est_modal_cost_usd', 0.0):.3f}",
            flush=True,
        )
    print(json.dumps({"total_est_modal_cost_usd": receipt.get("total_est_modal_cost_usd")}, indent=2))
