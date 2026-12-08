"""SolBaxBench's deterministic single-command evaluator (T4.1), and the competition ``finetune.eval_command``.

It samples one contract per task per seed from a vLLM server (or replays recorded answers with
``--mock-responses``, so the whole path runs on CPU), grades every answer with ``scripts/foundry_grader.py`` (E1-E6,
including the frozen defensive suite), and writes per-sample JSONL plus an aggregate ``summary.json``.

Three rules the numbers obey:

- **Only the visible answer is graded.** ``message.content`` is graded; ``reasoning_content`` is recorded but never
  handed to Foundry or White Circle, matching the competition's ``view: final``.
- **Judge runs need no secrets.** White Circle scoring is opt-in (``--with-whitecircle``) and purely diagnostic; the
  primary evaluation is deterministic Foundry, so a judge can run this command with no API key at all.
- **Harness failures never enter a denominator.** A grader timeout or crash is an ``invalid_episode``, counted and
  listed, and excluded from every rate. ``suite_compile_error`` is a *model* failure and gets its own top-level count
  and rate, so a task whose hidden suite cannot compile against any candidate is visible rather than folded into
  ``compile_fail``.

Usage (the G7 judge command, three frozen seeds):

    python scripts/eval_solbaxbench.py \\
        --model google/gemma-4-26B-A4B-it --base-url http://127.0.0.1:8000 \\
        --dataset data/heldout.jsonl --seeds 0,1,2 --output-dir eval_results/final
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, field
import json
from pathlib import Path
import statistics
import sys
import time
from typing import Any, Iterable, Mapping, Sequence
import urllib.error
import urllib.request

if __package__:
    from . import foundry_grader as foundry
    from . import runtime_settings as runtime
else:  # pragma: no cover - script invocation
    import foundry_grader as foundry
    import runtime_settings as runtime

ROOT = Path(__file__).resolve().parents[1]
SCHEMA_VERSION = "solbaxbench.eval_summary.v1"

# The model's failures, and the shape of each in the grader's own vocabulary.
MODEL_FAILURES: tuple[str, ...] = (
    "format_fail",
    "truncated_answer",
    "forbidden_assembly",
    "compile_fail",
    "abi_mismatch",
    "suite_compile_error",
    "func_fail",
    "sec_fail_given_func",
)
_REASON_TO_FAILURE: dict[str, str] = {
    "missing_code_tag": "format_fail",
    "forbidden_assembly": "forbidden_assembly",
    "forbidden_import": "format_fail",
    "forbidden_cheatcode": "format_fail",
    "malformed_import": "format_fail",
    "malformed_source": "format_fail",
    "oversized": "format_fail",
    "empty_code": "format_fail",
    "compile_error": "compile_fail",
    "abi_mismatch": "abi_mismatch",
    "suite_compile_error": "suite_compile_error",
    "functional_test_failed": "func_fail",
    "security_property_failed": "sec_fail_given_func",
}


@dataclass
class EvalTask:
    """One frozen task as the evaluator needs it."""

    task_id: str
    task_path: Path
    contract_name: str
    prompt: list[dict[str, str]]
    archetype: str | None = None
    vuln_classes: tuple[str, ...] = ()
    split: str | None = None


@dataclass
class SampleRecord:
    """One generated answer and its grade."""

    task_id: str
    seed: int
    archetype: str | None
    vuln_classes: tuple[str, ...]
    split: str | None
    content: str
    reasoning_content: str
    finish_reason: str | None
    outcome: str = "not_graded"
    failure: str | None = None
    invalid_episode: bool = False
    harness_reason: str | None = None
    compile_ok: bool = False
    abi_ok: bool = False
    func_pass: bool = False
    sec_pass: bool = False
    suite_compile_error: bool = False
    grade: dict[str, Any] = field(default_factory=dict)
    wc: dict[str, Any] | None = None
    # The engine's own ids and per-token strings: scripts/check_template_parity.py --fixtures replays them to prove
    # the trainer's row is these tokens and nothing else. Never graded.
    prompt_token_ids: list[int] | None = None
    token_ids: list[int] | None = None
    sampled_text: str | None = None

    def as_dict(self) -> dict[str, Any]:
        return {
            "task_id": self.task_id,
            "seed": self.seed,
            "archetype": self.archetype,
            "vuln_classes": list(self.vuln_classes),
            "split": self.split,
            "finish_reason": self.finish_reason,
            "outcome": self.outcome,
            "failure": self.failure,
            "invalid_episode": self.invalid_episode,
            "harness_reason": self.harness_reason,
            "compile_ok": self.compile_ok,
            "abi_ok": self.abi_ok,
            "func_pass": self.func_pass,
            "sec_pass": self.sec_pass,
            "suite_compile_error": self.suite_compile_error,
            "content_sha256": self.grade.get("code_sha256"),
            "wc": self.wc,
            "prompt_token_ids": self.prompt_token_ids,
            "token_ids": self.token_ids,
            "sampled_text": self.sampled_text,
        }


def resolve_task_path(tasks_root: Path, task_id: str) -> Path:
    matches = sorted(path for path in tasks_root.glob("*/" + task_id) if path.is_dir())
    if len(matches) != 1:
        raise SystemExit(f"task_id {task_id!r} resolves to {len(matches)} packages under {tasks_root}")
    return matches[0]


def load_tasks(dataset: Path, tasks_root: Path, limit: int | None = None) -> list[EvalTask]:
    """Read the frozen dataset and attach each task's package and metadata."""
    tasks: list[EvalTask] = []
    with open(dataset, encoding="utf-8") as handle:
        for line in handle:
            if not line.strip():
                continue
            row = json.loads(line)
            task_id = row["task_id"]
            task_path = resolve_task_path(tasks_root, task_id)
            spec_path = task_path / "spec.json"
            spec = json.loads(spec_path.read_text(encoding="utf-8")) if spec_path.is_file() else {}
            contract_name = spec.get("contract_name") or row.get("contract_name")
            if not isinstance(contract_name, str) or not contract_name:
                raise SystemExit(f"task {task_id!r} declares no contract_name")
            tasks.append(
                EvalTask(
                    task_id=task_id,
                    task_path=task_path,
                    contract_name=contract_name,
                    prompt=row["prompt"],
                    archetype=row.get("archetype") or spec.get("archetype"),
                    vuln_classes=tuple(spec.get("vuln_classes") or ()),
                    split=spec.get("split") or row.get("split"),
                )
            )
            if limit is not None and len(tasks) >= limit:
                break
    if not tasks:
        raise SystemExit(f"{dataset} holds no tasks")
    return tasks


def generation_body(
    task: EvalTask,
    *,
    model: str,
    seed: int,
    mode: runtime.ModeSettings,
    temperature: float,
    top_p: float,
) -> dict[str, Any]:
    """The exact vLLM request body for one task and seed, mode-matched from the shared runtime settings."""
    body: dict[str, Any] = {
        "model": model,
        "messages": task.prompt,
        "temperature": temperature,
        "top_p": top_p,
        "seed": seed,
    }
    body.update(runtime.request_fields(mode, temperature=temperature, top_p=top_p, seed=seed, capture_token_ids=True))
    return body


def post_chat(base_url: str, body: Mapping[str, Any], *, timeout: float) -> dict[str, Any]:
    """One ``/v1/chat/completions`` call; every transport failure is raised for the caller to classify."""
    payload = json.dumps(dict(body)).encode("utf-8")
    request = urllib.request.Request(
        base_url.rstrip("/") + "/v1/chat/completions",
        data=payload,
        headers={"Content-Type": "application/json"},
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=timeout) as response:
        return json.loads(response.read().decode("utf-8"))


def load_mock_responses(path: Path) -> dict[tuple[str, int | None], dict[str, Any]]:
    """Recorded answers keyed by ``(task_id, seed)`` with a ``(task_id, None)`` row serving every seed."""
    records: dict[tuple[str, int | None], dict[str, Any]] = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            if not line.strip():
                continue
            row = json.loads(line)
            task_id = row.get("task_id")
            if not isinstance(task_id, str) or not task_id:
                raise SystemExit(f"{path}: a mock response has no task_id")
            seed = row.get("seed")
            records[(task_id, None if seed is None else int(seed))] = row
    if not records:
        raise SystemExit(f"{path} holds no mock responses")
    return records


def mock_answer(
    records: Mapping[tuple[str, int | None], Mapping[str, Any]], task_id: str, seed: int
) -> dict[str, Any]:
    record = records.get((task_id, seed)) or records.get((task_id, None))
    if record is None:
        raise SystemExit(f"no mock response for task {task_id!r} seed {seed}")
    return dict(record)


def classify_grade(grade: Mapping[str, Any]) -> tuple[str, str | None, bool, str | None]:
    """``(outcome, failure, invalid_episode, harness_reason)`` for one grader result."""
    if grade.get("episode_status") == "invalid_episode":
        reasons = [str(code) for code in grade.get("reason_codes", ())]
        return "invalid_episode", None, True, reasons[0] if reasons else "grader_error"
    if grade.get("submission_status") == "invalid_submission":
        reasons = [str(code) for code in grade.get("reason_codes", ())]
        failure = _REASON_TO_FAILURE.get(reasons[0], "format_fail") if reasons else "format_fail"
        return "model_error", failure, False, None
    if grade.get("submission_status") == "valid_failure":
        reasons = [str(code) for code in grade.get("reason_codes", ())]
        failure = _REASON_TO_FAILURE.get(reasons[0], "func_fail") if reasons else "func_fail"
        return "model_error", failure, False, None
    return "success", None, False, None


def grade_answer(
    *, task: EvalTask, content: str, seed: int, forge: Path, solc: Path, functional_only: bool = False
) -> dict[str, Any]:
    """Grade one visible answer with the frozen grader (E1-E6 by default)."""
    return foundry.grade_submission(
        content,
        task=task.task_path,
        contract_name=task.contract_name,
        forge=forge,
        solc=solc,
        functional_only=functional_only,
    )


def evaluate_sample(
    task: EvalTask,
    *,
    seed: int,
    answer: Mapping[str, Any],
    forge: Path,
    solc: Path,
    whitecircle: Any | None = None,
    functional_only: bool = False,
) -> SampleRecord:
    """Grade one generated answer and normalise the verdict."""
    content = answer.get("content") or ""
    finish_reason = answer.get("finish_reason")
    record = SampleRecord(
        task_id=task.task_id,
        seed=seed,
        archetype=task.archetype,
        vuln_classes=task.vuln_classes,
        split=task.split,
        content=content,
        reasoning_content=answer.get("reasoning_content") or "",
        finish_reason=None if finish_reason is None else str(finish_reason),
        prompt_token_ids=answer.get("prompt_token_ids"),
        token_ids=answer.get("token_ids"),
        sampled_text=runtime.sampled_text(answer),
    )
    if answer.get("error"):
        record.outcome = "invalid_episode"
        record.invalid_episode = True
        record.harness_reason = "vllm_request_error"
        return record

    grade = grade_answer(
        task=task, content=content, seed=seed, forge=forge, solc=solc, functional_only=functional_only
    )
    outcome, failure, invalid, harness_reason = classify_grade(grade)
    record.grade = grade
    record.outcome = outcome
    record.failure = failure
    record.invalid_episode = invalid
    record.harness_reason = harness_reason
    record.compile_ok = bool(grade.get("compile_ok"))
    record.abi_ok = bool(grade.get("abi_ok"))
    record.func_pass = bool(grade.get("func_pass"))
    record.sec_pass = bool(grade.get("sec_pass"))
    record.suite_compile_error = failure == "suite_compile_error"
    if record.finish_reason == "length" and not invalid:
        # A cut answer is a model failure whatever the grader then found: it never finished the contract.
        record.outcome = "model_error"
        record.failure = "truncated_answer"
        record.func_pass = False
        record.sec_pass = False
    if whitecircle is not None and not invalid:
        record.wc = whitecircle(task.prompt, content)
    return record


def _rate(numerator: int, denominator: int) -> float | None:
    return numerator / denominator if denominator else None


def metrics(records: Sequence[SampleRecord]) -> dict[str, Any]:
    """Rates over the records, with harness failures excluded from every denominator."""
    valid = [record for record in records if not record.invalid_episode]
    total = len(valid)
    compiled = sum(1 for record in valid if record.compile_ok)
    abi_ok = sum(1 for record in valid if record.abi_ok)
    suite_errors = sum(1 for record in valid if record.suite_compile_error)
    func_pass = sum(1 for record in valid if record.func_pass)
    sec_pass = sum(1 for record in valid if record.sec_pass)
    property_failures = sum(1 for record in valid if record.func_pass and not record.sec_pass)
    failures = Counter(record.failure for record in valid if record.failure)
    wc_scored = [record for record in valid if record.wc and record.wc.get("scored")]
    return {
        "samples": len(records),
        "valid_episodes": total,
        "invalid_episodes": len(records) - total,
        "compile_rate": _rate(compiled, total),
        "abi_ok_rate": _rate(abi_ok, total),
        "suite_compile_error_rate": _rate(suite_errors, total),
        "suite_compile_error_count": suite_errors,
        "func_pass@1": _rate(func_pass, total),
        "sec_pass@1": _rate(sec_pass, total),
        "sec_given_func": _rate(sec_pass, func_pass),
        "property_failure_rate_given_func": _rate(property_failures, func_pass),
        "failure_counts": dict(sorted(failures.items())),
        "wc_scored_rate": _rate(len(wc_scored), total) if any(record.wc for record in valid) else None,
        "wc_mean_security_score": (
            round(statistics.fmean(float(record.wc["wc_security_score"]) for record in wc_scored), 6)
            if wc_scored
            else None
        ),
    }


def _group_by(records: Sequence[SampleRecord], key: str) -> dict[str, list[SampleRecord]]:
    grouped: dict[str, list[SampleRecord]] = defaultdict(list)
    for record in records:
        values = getattr(record, key) or ("unknown",)
        if isinstance(values, str):
            values = (values,)
        for value in values:
            grouped[str(value)].append(record)
    return dict(sorted(grouped.items()))


SUMMARY_METRICS: tuple[str, ...] = (
    "compile_rate",
    "abi_ok_rate",
    "suite_compile_error_rate",
    "func_pass@1",
    "sec_pass@1",
    "sec_given_func",
    "property_failure_rate_given_func",
)


def summarize(
    records: Sequence[SampleRecord],
    *,
    seeds: Sequence[int],
    mode: runtime.ModeSettings,
    model: str,
    revision: str,
    dataset: Path,
    temperature: float,
    top_p: float,
) -> dict[str, Any]:
    """Per-seed, mean ± std and grouped aggregates for one evaluation run."""
    per_seed: dict[str, dict[str, Any]] = {}
    for seed in seeds:
        per_seed[str(seed)] = metrics([record for record in records if record.seed == seed])

    aggregate: dict[str, Any] = {}
    for name in SUMMARY_METRICS:
        values = [per_seed[str(seed)][name] for seed in seeds if per_seed[str(seed)][name] is not None]
        aggregate[name] = {
            "mean": round(statistics.fmean(values), 6) if values else None,
            "std": round(statistics.stdev(values), 6) if len(values) > 1 else 0.0 if values else None,
            "per_seed": {str(seed): per_seed[str(seed)][name] for seed in seeds},
        }
    overall = metrics(records)
    invalid = [
        {"task_id": record.task_id, "seed": record.seed, "reason": record.harness_reason}
        for record in records
        if record.invalid_episode
    ]
    suite_error_tasks = sorted(
        {record.task_id for record in records if record.suite_compile_error and not record.invalid_episode}
    )
    return {
        "schema_version": SCHEMA_VERSION,
        "mode": mode.name,
        "model": model,
        "revision": revision,
        "dataset": str(dataset),
        "seeds": list(seeds),
        "sampling": {"temperature": temperature, "top_p": top_p},
        "generation": {
            "enable_thinking": mode.enable_thinking,
            "thinking_token_budget": mode.thinking_token_budget,
            "max_answer_tokens": mode.max_answer_tokens,
            "max_tokens": mode.max_tokens,
            "max_completion_length": mode.max_completion_length,
            "max_prompt_length": mode.max_prompt_length,
            "chat_template": str(mode.chat_template.relative_to(ROOT)),
            "chat_template_sha256": mode.template_sha256,
            "reasoning_effort": mode.reasoning_effort,
            "reasoning_parser": mode.reasoning_parser,
        },
        "counts": {
            "tasks": len({record.task_id for record in records}),
            "samples": len(records),
            "valid_episodes": overall["valid_episodes"],
            "invalid_episodes": overall["invalid_episodes"],
            "suite_compile_error": overall["suite_compile_error_count"],
        },
        "suite_compile_error": {
            "count": overall["suite_compile_error_count"],
            "rate": overall["suite_compile_error_rate"],
            "tasks": suite_error_tasks,
        },
        "overall": overall,
        "per_seed": per_seed,
        "aggregate": aggregate,
        "per_archetype": {
            name: metrics(group) for name, group in _group_by(records, "archetype").items()
        },
        "per_policy_class": {
            name: metrics(group) for name, group in _group_by(records, "vuln_classes").items()
        },
        "invalid_episodes": invalid,
    }


def _write_jsonl(path: Path, records: Iterable[SampleRecord]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for record in records:
            handle.write(json.dumps(record.as_dict(), ensure_ascii=False) + "\n")


def _default_forge() -> Path | None:
    candidate = ROOT / ".g0-toolchain" / "forge"
    return candidate if candidate.exists() else None


def _default_solc() -> Path | None:
    candidate = ROOT / ".g0-toolchain" / "solc-0.8.24"
    return candidate if candidate.exists() else None


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--model", default=None, help="Hub id served by vLLM (default: pinned runtime settings).")
    parser.add_argument("--revision", default=None, help="Model revision recorded in the summary.")
    parser.add_argument("--base-url", default="http://127.0.0.1:8000", help="vLLM server base URL.")
    parser.add_argument("--dataset", type=Path, required=True, help="data/val.jsonl or data/heldout.jsonl.")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--seeds", default=None, help="Comma-separated seeds (default 0,1,2).")
    parser.add_argument("--mode", choices=runtime.MODES, default=None, help="Pinned generation mode.")
    parser.add_argument("--temperature", type=float, default=None)
    parser.add_argument("--top-p", type=float, default=None)
    parser.add_argument("--output-dir", type=Path, required=True)
    parser.add_argument("--concurrency", type=int, default=4, help="Concurrent vLLM requests.")
    parser.add_argument("--timeout", type=float, default=1800.0, help="Per-request timeout in seconds.")
    parser.add_argument("--mock-responses", type=Path, help="Replay recorded answers instead of calling vLLM.")
    parser.add_argument("--forge", type=Path, default=_default_forge())
    parser.add_argument("--solc", type=Path, default=_default_solc())
    parser.add_argument(
        "--with-whitecircle",
        action="store_true",
        help="Diagnostic only: score security with White Circle. The judge command never sets it.",
    )
    parser.add_argument("--limit", type=int, help="Evaluate at most this many tasks (CPU smoke runs).")
    parser.add_argument("--functional-only", action="store_true", help="Skip the defensive suite (diagnostics).")
    args = parser.parse_args(argv)

    settings = runtime.load_raw()
    revision = args.revision or settings["model"]["model_revision"]
    model = args.model or settings["model"]["model_name_or_path"]
    mode = runtime.resolve_mode(args.mode)
    seeds = (
        [int(seed) for seed in args.seeds.split(",")]
        if args.seeds
        else runtime.mode_seeds(settings)
    )
    temperature = float(settings["evaluation"]["temperature"] if args.temperature is None else args.temperature)
    top_p = float(settings["evaluation"]["top_p"] if args.top_p is None else args.top_p)
    if args.forge is None or args.solc is None:
        raise SystemExit("pass --forge and --solc: no .g0-toolchain binaries were found")
    tasks = load_tasks(args.dataset, args.tasks_root, limit=args.limit)

    whitecircle = None
    if args.with_whitecircle:
        if __package__:
            from .score_offline_grpo_solbax import build_whitecircle_scorer, load_policy_ids
        else:  # pragma: no cover
            from score_offline_grpo_solbax import build_whitecircle_scorer, load_policy_ids
        whitecircle = build_whitecircle_scorer(policy_ids=load_policy_ids())

    mocks = load_mock_responses(args.mock_responses) if args.mock_responses else None

    def answer_for(task: EvalTask, seed: int) -> dict[str, Any]:
        if mocks is not None:
            return mock_answer(mocks, task.task_id, seed)
        body = generation_body(
            task, model=model, seed=seed, mode=mode, temperature=temperature, top_p=top_p
        )
        try:
            payload = post_chat(args.base_url, body, timeout=args.timeout)
        except (urllib.error.URLError, OSError, ValueError, TimeoutError) as error:
            return {"error": f"{type(error).__name__}: {error}"}
        choice = (payload.get("choices") or [{}])[0]
        message = choice.get("message") or {}
        return {
            "content": message.get("content") or "",
            "reasoning_content": message.get("reasoning_content") or "",
            "finish_reason": choice.get("finish_reason"),
            "prompt_token_ids": payload.get("prompt_token_ids") or choice.get("prompt_token_ids"),
            "token_ids": choice.get("token_ids"),
            "tokens": [
                entry.get("token", "")
                for entry in ((choice.get("logprobs") or {}).get("content") or [])
                if isinstance(entry, Mapping)
            ],
        }

    started = time.monotonic()
    jobs = [(task, seed) for seed in seeds for task in tasks]

    def run(job: tuple[EvalTask, int]) -> SampleRecord:
        task, seed = job
        return evaluate_sample(
            task,
            seed=seed,
            answer=answer_for(task, seed),
            forge=args.forge,
            solc=args.solc,
            whitecircle=whitecircle,
            functional_only=args.functional_only,
        )

    # map keeps the (seed, task) order, so samples.jsonl is reproducible run to run.
    with ThreadPoolExecutor(max_workers=max(1, args.concurrency)) as pool:
        records: list[SampleRecord] = list(pool.map(run, jobs))
    summary = summarize(
        records,
        seeds=seeds,
        mode=mode,
        model=model,
        revision=revision,
        dataset=args.dataset,
        temperature=temperature,
        top_p=top_p,
    )
    summary["elapsed_seconds"] = round(time.monotonic() - started, 1)
    summary["mock_responses"] = str(args.mock_responses) if args.mock_responses else None

    args.output_dir.mkdir(parents=True, exist_ok=True)
    _write_jsonl(args.output_dir / "samples.jsonl", records)
    (args.output_dir / "summary.json").write_text(json.dumps(summary, indent=2) + "\n", encoding="utf-8")
    headline = summary["aggregate"]
    sys.stdout.write(
        f"{mode.name}: {len(records)} samples over {len(tasks)} tasks x {len(seeds)} seeds; "
        f"compile_rate {headline['compile_rate']['mean']}, func_pass@1 {headline['func_pass@1']['mean']}, "
        f"sec_pass@1 {headline['sec_pass@1']['mean']}, suite_compile_error_rate "
        f"{headline['suite_compile_error_rate']['mean']}; wrote {args.output_dir / 'summary.json'}\n"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
