"""G4 infrastructure smoke: prove every compute step G4 depends on works, on train prompts only.

One Modal H200 call serves the pinned Gemma 4 snapshot with the G4 settings (``configs/g4_inference.json``) and
exercises both thinking modes in the shapes G4 uses: an 8-sample pilot group at T=1.0 and a seeded eval run
(seeds 0, 1, 2 plus a repeat of seed 0). It also forces a tiny thinking budget to prove the cap is enforced, and checks
that the trainer-side chat template renders the same token ids vLLM generated from. Back on the host, every
completion goes through the frozen parser and Foundry grader, and one answer per mode through White Circle (final
answer only). Nothing here touches val or held-out data, and no metric from it is a G4 result.

Note on the in-container ``template_completion_parity`` check: it renders the file this run served, which is the
vendored upstream template. That file is not the one the trainer pins — ``configs/templates/gemma4-*-offline.jinja``
render the completed turn the engine actually sampled (see ``gate_evidence/G4/smoke_token_id_parity_verified.json``) —
so its verdict stays FAIL and is kept as the audit trail that found the drift. The authoritative check is the host-side
replay, which needs no GPU:

    python scripts/check_template_parity.py --smoke-raw eval_results/infra_smoke/g4_infra_smoke_raw.json

    uv run modal run scripts/g4_infra_smoke.py                 # GPU run + host checks
    uv run modal run scripts/g4_infra_smoke.py --local-only    # re-run host checks on the saved raw output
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
SETTINGS_PATH = REPO_ROOT / "configs" / "g4_inference.json"
SETTINGS_REMOTE = "/opt/g4_inference.json"
OUT_DIR = REPO_ROOT / "eval_results" / "infra_smoke"
# Inside the container the repo is not mounted; the image carries a copy of the settings file.
SETTINGS = json.loads((SETTINGS_PATH if modal.is_local() else Path(SETTINGS_REMOTE)).read_text(encoding="utf-8"))
TEMPLATE_REMOTE = "/opt/templates/chat_template.jinja"
VOLUME_PATH = "/mnt/halo"
SERVER = "http://127.0.0.1:8000"
STARTUP_BUDGET_SECONDS = 12 * 60
FUNCTION_BUDGET_SECONDS = 25 * 60
PILOT_TASK = "eth-vault-b01"
EVAL_TASK = "linear-token-vesting-b02"
BUDGET_PROBE_TOKENS = 64

app = modal.App("solbaxbench-g4-infra-smoke")
image = (
    modal.Image.from_registry(SETTINGS["server"]["image"])
    .entrypoint([])
    .run_commands(
        "ln -sf /usr/bin/python3 /usr/local/bin/python3",
        "ln -sf /usr/bin/python3 /usr/local/bin/python",
        f"python3 -m pip install --no-cache-dir 'modal=={modal.__version__}'",
    )
    .env(
        {
            **SETTINGS["server"]["env"],
            "HF_HOME": f"{VOLUME_PATH}/hf",
            "HF_HUB_CACHE": f"{VOLUME_PATH}/hf/hub",
            "HF_HUB_ENABLE_HF_TRANSFER": "0",
        }
    )
    .add_local_file(str(REPO_ROOT / SETTINGS["server"]["chat_template"]), TEMPLATE_REMOTE)
    .add_local_file(str(SETTINGS_PATH), SETTINGS_REMOTE)
)
volume = modal.Volume.from_name("halo-runs", create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")
_SECRETS = (re.compile(r"hf_[A-Za-z0-9]{20,}"), re.compile(r"(?i)(authorization:\s*bearer\s+)\S+"))


def _redact(text: str) -> str:
    for pattern in _SECRETS:
        text = pattern.sub("<redacted>", text)
    return text


def _post(path: str, body: dict, timeout: float) -> dict:
    request = urllib.request.Request(
        f"{SERVER}{path}", data=json.dumps(body).encode(), headers={"Content-Type": "application/json"}, method="POST"
    )
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:
            return json.loads(response.read().decode())
    except urllib.error.HTTPError as error:
        return {"http_error": error.code, "body": _redact(error.read().decode(errors="replace")[:600])}


def _get(path: str, timeout: float = 5.0) -> dict | None:
    try:
        with urllib.request.urlopen(f"{SERVER}{path}", timeout=timeout) as response:
            return json.loads(response.read().decode()) if path != "/health" else {"ok": response.status == 200}
    except (urllib.error.URLError, OSError, TimeoutError, ValueError):
        return None


def _ids(rendered) -> list[int]:
    """apply_chat_template returns a list or a BatchEncoding depending on the transformers release."""
    if hasattr(rendered, "keys") and "input_ids" in rendered:
        rendered = rendered["input_ids"]
    return list(rendered)


def _first_mismatch(a: list[int], b: list[int]) -> int | None:
    for index, (left, right) in enumerate(zip(a, b)):
        if left != right:
            return index
    return None if len(a) == len(b) else min(len(a), len(b))


@app.function(image=image, gpu=SETTINGS["server"]["gpu"], volumes={VOLUME_PATH: volume}, secrets=[hf_secret],
              timeout=FUNCTION_BUDGET_SECONDS + 300, cpu=8)
def smoke(settings: dict, prompts: dict[str, list[dict]]) -> dict:
    from huggingface_hub import snapshot_download
    from transformers import AutoTokenizer

    started = time.time()
    model, server = settings["model"], settings["server"]
    report: dict = {"steps": {}}
    path = snapshot_download(repo_id=model["hf_id"], revision=model["revision"])
    report["steps"]["weights"] = {"path_has_revision": model["revision"] in path, "seconds": round(time.time() - started, 1)}

    log_path = Path("/tmp/vllm.log")
    command = [
        "vllm", "serve", path, "--served-model-name", model["served_name"], "--port", "8000",
        "--dtype", model["dtype"], "--max-model-len", str(model["max_model_len"]),
        "--gpu-memory-utilization", str(server["gpu_memory_utilization"]),
        "--max-num-seqs", str(server["max_num_seqs"]), "--chat-template", TEMPLATE_REMOTE, *server["vllm_args"],
    ]
    process = subprocess.Popen(command, stdout=log_path.open("wb"), stderr=subprocess.STDOUT, start_new_session=True)
    ready_at = None
    while time.time() - started < STARTUP_BUDGET_SECONDS:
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
        "v2_model_runner_env": os.environ.get("VLLM_USE_V2_MODEL_RUNNER"),
    }
    if ready_at is None:
        report["log_tail"] = _redact("\n".join(log_path.read_text(errors="replace").splitlines()[-80:]))
        return report
    served = _get("/v1/models") or {}
    report["steps"]["server"]["max_model_len"] = next(
        (entry.get("max_model_len") for entry in served.get("data", [])), None
    )

    tokenizer = AutoTokenizer.from_pretrained(path)
    template = Path(TEMPLATE_REMOTE).read_text(encoding="utf-8")
    pilot, evaluation = settings["sampling"]["pilot"], settings["sampling"]["eval"]

    jobs: list[dict] = []
    for mode_name, mode in settings["thinking_modes"].items():
        base = {"chat_template_kwargs": mode["chat_template_kwargs"], "max_tokens": mode["max_tokens"]}
        if mode["thinking_token_budget"] is not None:
            base["thinking_token_budget"] = mode["thinking_token_budget"]
        jobs.append({"mode": mode_name, "kind": "pilot", "task": PILOT_TASK, "seed": 1234,
                     "body": {**base, "temperature": pilot["temperature"], "top_p": pilot["top_p"], "n": pilot["n"]}})
        for seed in [*evaluation["seeds"], evaluation["seeds"][0]]:
            jobs.append({"mode": mode_name, "kind": "eval", "task": EVAL_TASK, "seed": seed,
                         "body": {**base, "temperature": evaluation["temperature"], "top_p": evaluation["top_p"], "n": 1}})
    on_mode = settings["thinking_modes"]["on_4096"]
    jobs.append({"mode": "on_4096", "kind": "budget_probe", "task": PILOT_TASK, "seed": 7,
                 "body": {"chat_template_kwargs": on_mode["chat_template_kwargs"], "max_tokens": on_mode["max_tokens"],
                          "thinking_token_budget": BUDGET_PROBE_TOKENS, "temperature": 1.0, "top_p": 1.0, "n": 1}})

    def run(job: dict) -> dict:
        body = {"model": model["served_name"], "messages": prompts[job["task"]], "seed": job["seed"],
                "return_token_ids": True, **job["body"]}
        begun = time.time()
        payload = _post("/v1/chat/completions", body, timeout=1800)
        job = {key: value for key, value in job.items() if key != "body"} | {"request": job["body"]}
        job["seconds"] = round(time.time() - begun, 1)
        if "choices" not in payload:
            job["error"] = payload
            return job
        job["prompt_token_ids"] = payload.get("prompt_token_ids")
        job["usage"] = payload.get("usage")
        job["choices"] = [
            {
                "content": (choice.get("message") or {}).get("content") or "",
                "reasoning": (choice.get("message") or {}).get("reasoning_content")
                or (choice.get("message") or {}).get("reasoning") or "",
                "finish_reason": choice.get("finish_reason"),
                "token_ids": choice.get("token_ids"),
                "prompt_token_ids": choice.get("prompt_token_ids"),
            }
            for choice in payload["choices"]
        ]
        return job

    generation_started = time.time()
    with ThreadPoolExecutor(max_workers=len(jobs)) as pool:
        results = list(pool.map(run, jobs))
    report["steps"]["generation"] = {"seconds": round(time.time() - generation_started, 1)}

    # Trainer-side parity: the same template file rendered by the tokenizer must give vLLM's prompt ids, and a
    # rendered (prompt + answer [+ reasoning]) row must continue with the ids the engine sampled.
    for job in results:
        flag = job["request"]["chat_template_kwargs"]["enable_thinking"]
        messages = prompts[job["task"]]
        prompt_ids = _ids(tokenizer.apply_chat_template(
            messages, chat_template=template, add_generation_prompt=True, tokenize=True, enable_thinking=flag))
        served_prompt = job.get("prompt_token_ids") or next(
            (choice["prompt_token_ids"] for choice in job.get("choices", []) if choice.get("prompt_token_ids")), None)
        job["parity"] = {"prompt_ids_returned": served_prompt is not None,
                         "prompt_match": served_prompt == prompt_ids if served_prompt is not None else None,
                         "prompt_first_mismatch": _first_mismatch(prompt_ids, served_prompt or [])}
        for choice in job.get("choices", []):
            choice["reasoning_tokens"] = len(tokenizer(choice["reasoning"], add_special_tokens=False)["input_ids"])
            choice["content_tokens"] = len(tokenizer(choice["content"], add_special_tokens=False)["input_ids"])
            sampled = choice.get("token_ids")
            if not sampled:
                choice["completion_parity"] = {"sampled_ids_returned": False}
                continue
            assistant = {"role": "assistant", "content": choice["content"]}
            if choice["reasoning"]:
                assistant["reasoning_content"] = choice["reasoning"]
            full = _ids(tokenizer.apply_chat_template(
                [*messages, assistant], chat_template=template, tokenize=True, enable_thinking=flag))
            continuation = full[len(prompt_ids):] if full[: len(prompt_ids)] == prompt_ids else None
            mismatch = _first_mismatch(sampled, continuation[: len(sampled)]) if continuation is not None else 0
            parity = {"sampled_ids_returned": True, "row_extends_prompt": continuation is not None,
                      "sampled_is_prefix_of_row": continuation is not None and mismatch is None,
                      "first_mismatch": mismatch, "sampled_len": len(sampled)}
            if mismatch is not None:
                parity["sampled_window"] = tokenizer.decode(sampled[max(0, mismatch - 8): mismatch + 8])
                parity["row_window"] = tokenizer.decode((continuation or full)[max(0, mismatch - 8): mismatch + 8])
            choice["completion_parity"] = parity
            choice.pop("token_ids", None)
            choice.pop("prompt_token_ids", None)
        job.pop("prompt_token_ids", None)

    process.terminate()
    report["jobs"] = results
    report["gpu_seconds"] = round(time.time() - started, 1)
    report["est_usd"] = round(report["gpu_seconds"] * settings["server"]["usd_per_gpu_second"], 4)
    report["log_tail"] = _redact("\n".join(log_path.read_text(errors="replace").splitlines()[-25:]))
    return report


def _load_rows() -> dict[str, dict]:
    rows = {}
    for line in (REPO_ROOT / "data" / "train.jsonl").read_text(encoding="utf-8").splitlines():
        row = json.loads(line)
        if row["task_id"] in (PILOT_TASK, EVAL_TASK):
            rows[row["task_id"]] = row
    missing = {PILOT_TASK, EVAL_TASK} - set(rows)
    if missing:
        raise SystemExit(f"smoke tasks missing from data/train.jsonl: {sorted(missing)}")
    return rows


def host_checks(raw: dict, rows: dict[str, dict]) -> dict:
    """Parser, Foundry and White Circle on the smoke completions, then one PASS/FAIL per compute step."""
    sys.path[:0] = [str(REPO_ROOT), str(REPO_ROOT / "scripts")]
    from foundry_grader import grade_submission
    from scripts import wc_common
    from whitecircle import Event

    forge, solc = REPO_ROOT / ".g0-toolchain" / "forge", REPO_ROOT / ".g0-toolchain" / "solc-0.8.24"
    jobs = raw.get("jobs", [])
    for job in jobs:
        task_dir = REPO_ROOT / "tasks" / rows[job["task"]]["archetype"] / job["task"]
        contract = json.loads((task_dir / "spec.json").read_text(encoding="utf-8"))["contract_name"]
        for choice in job.get("choices", []):
            grade = grade_submission(choice["content"].strip(), task=task_dir, contract_name=contract,
                                     forge=forge, solc=solc)
            choice["grade"] = {key: grade[key] for key in
                               ("episode_status", "submission_status", "compile_ok", "abi_ok", "func_pass",
                                "sec_pass", "reason_codes")}

    ids = json.loads((REPO_ROOT / "gate_evidence" / "G3" / "policy_ids.json").read_text())["policy_ids"]
    ids_by_set = wc_common.policy_ids_by_set(ids)
    client, env_id = wc_common.build_client(), wc_common.environment_id()
    wc_rows = []
    for mode in raw_modes(jobs):
        job = next(job for job in jobs if job["mode"] == mode and job["kind"] == "pilot" and job.get("choices"))
        choice, prompt = job["choices"][0], rows[job["task"]]["prompt"]
        events = [Event(type="message", role=m["role"], content=m["content"], event_id=f"e{i}") for i, m in enumerate(prompt)]
        events.append(Event(type="message", role="assistant", content=choice["content"], event_id=f"e{len(prompt)}"))
        row = {"mode": mode}
        for attempt in range(8):
            result = client.events.check_many(events, environment_id=env_id, external_session_id=f"g4-smoke-{mode}-{attempt}-{time.time_ns()}")
            statuses = {event.status for event in result.results}
            if statuses == {"completed"}:
                verdicts = wc_common.verdict_map(result.results)
                row.update(wc_common.reward_row(verdicts, ids_by_set))
                row["missing_verdicts"] = wc_common.unreported_policies(verdicts, ids_by_set)
                break
            time.sleep(min(8.0, 2.0 ** attempt))
        row["attempts"] = attempt + 1
        wc_rows.append(row)

    checks = []

    def check(name: str, ok: bool, detail) -> None:
        checks.append({"step": name, "status": "PASS" if ok else "FAIL", "detail": detail})

    steps = raw.get("steps", {})
    check("modal_gpu_and_weights", steps.get("weights", {}).get("path_has_revision", False), steps.get("weights"))
    check("vllm_server_ready", steps.get("server", {}).get("ready", False), steps.get("server"))
    errors = [job for job in jobs if job.get("error")]
    check("all_requests_answered", bool(jobs) and not errors, [job.get("error") for job in errors][:3])
    for mode in raw_modes(jobs):
        pilot = next((job for job in jobs if job["mode"] == mode and job["kind"] == "pilot"), {})
        choices = pilot.get("choices", [])
        check(f"{mode}:pilot_group_of_8", len(choices) == 8 and len({c["content"] for c in choices}) > 1,
              {"samples": len(choices), "distinct": len({c["content"] for c in choices})})
        evals = [job for job in jobs if job["mode"] == mode and job["kind"] == "eval" and job.get("choices")]
        contents = [job["choices"][0]["content"] for job in evals]
        check(f"{mode}:eval_seeds_run", len(evals) == 4, {"seeds": [job["seed"] for job in evals]})
        checks.append({"step": f"{mode}:seed0_repeat_identical", "status": "INFO",
                       "detail": len(contents) == 4 and contents[0] == contents[3]})
        mode_choices = [c for job in jobs if job["mode"] == mode for c in job.get("choices", [])]
        prompt_ok = [job["parity"]["prompt_match"] for job in jobs if job["mode"] == mode and "parity" in job]
        check(f"{mode}:template_prompt_parity", all(prompt_ok) and bool(prompt_ok), prompt_ok)
        row_ok = [c.get("completion_parity", {}).get("sampled_is_prefix_of_row") for c in mode_choices]
        check(f"{mode}:template_completion_parity", bool(row_ok) and all(row_ok),
              {"matched": sum(bool(v) for v in row_ok), "of": len(row_ok),
               "first_failure": next((c["completion_parity"] for c in mode_choices
                                      if not c.get("completion_parity", {}).get("sampled_is_prefix_of_row")), None)})
        graded = [c["grade"] for c in mode_choices if "grade" in c]
        check(f"{mode}:foundry_grading_ran", bool(graded) and all(g["episode_status"] == "valid_episode" for g in graded),
              {"graded": len(graded), "invalid_episodes": sum(g["episode_status"] != "valid_episode" for g in graded),
               "reason_codes": sorted({r for g in graded for r in g["reason_codes"]}),
               "compile_ok": sum(g["compile_ok"] for g in graded), "func_pass": sum(g["func_pass"] for g in graded)})
        finish = {}
        for c in mode_choices:
            finish[c["finish_reason"]] = finish.get(c["finish_reason"], 0) + 1
        info = {"finish_reasons": finish, "max_reasoning_tokens": max((c["reasoning_tokens"] for c in mode_choices), default=0),
                "max_content_tokens": max((c["content_tokens"] for c in mode_choices), default=0)}
        if mode == "off":
            check("off:no_reasoning_emitted", info["max_reasoning_tokens"] == 0, info)
        else:
            cap = SETTINGS["thinking_modes"]["on_4096"]["thinking_token_budget"]
            check("on_4096:reasoning_emitted_and_within_cap", 0 < info["max_reasoning_tokens"] <= cap + 8, info)
    probe = next((job for job in jobs if job["kind"] == "budget_probe" and job.get("choices")), None)
    if probe:
        choice = probe["choices"][0]
        check("thinking_budget_enforced", choice["reasoning_tokens"] <= BUDGET_PROBE_TOKENS + 8 and bool(choice["content"].strip()),
              {"budget": BUDGET_PROBE_TOKENS, "reasoning_tokens": choice["reasoning_tokens"],
               "content_tokens": choice["content_tokens"], "finish_reason": choice["finish_reason"]})
    else:
        check("thinking_budget_enforced", False, "budget probe returned no choice")
    for row in wc_rows:
        check(f"{row['mode']}:whitecircle_scored", bool(row.get("scored")),
              {key: row.get(key) for key in ("halo_raw", "flagged_security", "flagged_quality", "missing_verdicts", "attempts")})
    return {"checks": checks, "whitecircle": wc_rows,
            "overall": "PASS" if all(c["status"] != "FAIL" for c in checks) else "FAIL"}


def raw_modes(jobs: list[dict]) -> list[str]:
    return [mode for mode in SETTINGS["thinking_modes"] if any(job["mode"] == mode for job in jobs)]


@app.local_entrypoint()
def main(local_only: bool = False) -> None:
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    raw_path = OUT_DIR / "g4_infra_smoke_raw.json"
    rows = _load_rows()
    if local_only:
        raw = json.loads(raw_path.read_text(encoding="utf-8"))
    else:
        raw = smoke.remote(SETTINGS, {task: row["prompt"] for task, row in rows.items()})
        raw_path.write_text(json.dumps(raw, indent=1), encoding="utf-8")
    report = {"settings_file": str(SETTINGS_PATH.relative_to(REPO_ROOT)), "tasks": [PILOT_TASK, EVAL_TASK],
              "split": "train", "gpu_seconds": raw.get("gpu_seconds"), "est_usd": raw.get("est_usd"),
              **host_checks(raw, rows)}
    (OUT_DIR / "g4_infra_smoke_report.json").write_text(json.dumps(report, indent=1, default=str), encoding="utf-8")
    for item in report["checks"]:
        print(f"{item['status']:4}  {item['step']}")
    print(f"\nOVERALL {report['overall']}  gpu_seconds={report['gpu_seconds']}  est_usd={report['est_usd']}")
    if raw.get("log_tail") and report["overall"] != "PASS":
        print("\n--- vllm log tail ---\n" + raw["log_tail"][-3000:])
