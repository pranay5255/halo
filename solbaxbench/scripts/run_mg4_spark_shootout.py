"""MG4 / MT4.1: the ``Muse Spark 1.3`` frontier ceiling shootout over the frozen ``FG`` val and held-out splits.

    PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_spark_shootout
    PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_spark_shootout --splits val,heldout --model muse-spark-1.3 \\
        --max-tokens 16384 --concurrency 6 --limit 5

The question this answers is a ceiling, not a comparison: how far above both trained arms does Meta's own frontier
model sit on the exact tasks the experiment scores, under one frozen prompt contract. So the run is deliberately thin
and boring:

- one seed (``0``) per task, ``temperature=0.6``, ``top_p=0.95``, ``max_tokens`` 16,384, at
  ``https://api.meta.ai/v1/chat/completions``;
- the dataset rows are ``data/final/val.jsonl`` (43) and untouched ``data/final/heldout.jsonl`` (48), read as frozen;
- grading is the **unmodified** ``scripts/eval_solbaxbench.py`` with ``--mock-responses``, so the ceiling is measured by
  the same offline Foundry ``E1-E5`` grader with the same ``solc 0.8.24`` as every other arm.

Three operational rules, because a ceiling run costs real API credits and can lose completions in ways that look like
model failures:

1. **Every completion is cached before it is used.** ``eval_results/meta/spark_shootout/{split}_raw.jsonl`` is appended
   row by row, and a rerun plans only the ``(task_id, seed)`` pairs it does not already hold. An interrupted session
   therefore wastes no API call, which is also why the cache is written before grading starts.
2. **A reasoning-only answer is a result, not a crash.** When the model spends its whole budget reasoning, the API
   returns ``content: null`` with ``finish_reason: "length"``. That row is recorded with ``content_was_null`` and an
   empty answer, and it enters the truncation count instead of raising.
3. **Held-out stays aggregate-only.** ``data/final/heldout.jsonl`` is untouched provenance: for that split this script
   prints and stores only rates, aggregate class/family counts and truncation statistics. No held-out completion text is
   ever printed, quoted or copied into ``gate_evidence/MG4/muse_spark_1_3_eval_ceiling.json``.

The secret is read from ``META_MUSE_API_KEY`` in the environment or the ignored ``.env`` and never printed, logged or
recorded.
"""

from __future__ import annotations

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import subprocess
import sys
import threading
import time
from typing import Any, Mapping, Sequence
import urllib.error
import urllib.request

if __package__:
    from .wc_common import load_env_file
else:  # pragma: no cover - script invocation
    from wc_common import load_env_file

ROOT = Path(__file__).resolve().parents[1]
META_DIR = ROOT / "eval_results" / "meta"
SPARK_DIR = META_DIR / "spark_shootout"
MG4_DIR = ROOT / "gate_evidence" / "MG4"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"

API_URL = "https://api.meta.ai/v1/chat/completions"
API_KEY_NAME = "META_MUSE_API_KEY"
MODEL = "muse-spark-1.3"
SEED = 0
TEMPERATURE = 0.6
TOP_P = 0.95
DEFAULT_MAX_TOKENS = 16384
DEFAULT_CONCURRENCY = 6
REQUEST_TIMEOUT = 3600.0
MAX_ATTEMPTS = 5
GRADE_CONCURRENCY = 8

SPLITS: dict[str, dict[str, Path]] = {
    "val": {"dataset": ROOT / "data" / "final" / "val.jsonl", "tasks_root": ROOT / "data" / "final" / "val_tasks"},
    "heldout": {
        "dataset": ROOT / "data" / "final" / "heldout.jsonl",
        "tasks_root": ROOT / "extensions" / "realworld" / "tasks",
    },
}
# The two splits whose completions may be read by a human: ``heldout`` is aggregate-only everywhere.
INSPECTABLE_SPLITS = ("val",)
HELDOUT_GUARD = "aggregate_only_no_completion_text_printed_or_stored_in_evidence"
AGGREGATE_METRICS = (
    "compile_rate",
    "abi_ok_rate",
    "suite_compile_error_rate",
    "func_pass@1",
    "sec_pass@1",
    "sec_given_func",
    "property_failure_rate_given_func",
)


def _utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    if not path.is_file():
        return []
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def _write_json(path: Path, payload: Mapping[str, Any]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps(payload, indent=2) + "\n", encoding="utf-8")


def _relative(path: Path) -> str:
    """A path as the repo records it, tolerating a directory outside the checkout (tests use a temp dir)."""
    try:
        return str(path.relative_to(ROOT))
    except ValueError:
        return str(path)


def cache_path(split: str) -> Path:
    """The resumable cache for one split: an interrupted session must never re-bill a completion."""
    return SPARK_DIR / f"{split}_raw.jsonl"


def _write_jsonl(path: Path, rows: Sequence[Mapping[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as handle:
        for row in rows:
            handle.write(json.dumps(row, ensure_ascii=False) + "\n")


def api_key() -> str:
    """The Meta API key, from the environment or the ignored ``.env``. The value is never printed."""
    value = (os.environ.get(API_KEY_NAME) or "").strip()
    if not value:
        value = (load_env_file().get(API_KEY_NAME) or "").strip()
    if not value:
        raise SystemExit(
            f"set {API_KEY_NAME} in the environment or in solbaxbench/.env; the shootout cannot run without it"
        )
    return value


def _redact(text: str) -> str:
    """Strip anything key-shaped out of an API error body before it reaches a row or a log."""
    key = os.environ.get(API_KEY_NAME) or (load_env_file().get(API_KEY_NAME) or "")
    out = str(text)
    if key:
        out = out.replace(key, "<redacted>")
    return out[:600]


def _post_completion(
    messages: Sequence[Mapping[str, Any]],
    *,
    key: str,
    model: str,
    max_tokens: int,
    temperature: float = TEMPERATURE,
    top_p: float = TOP_P,
) -> dict[str, Any]:
    """One OpenAI-compatible ``chat/completions`` call, retried on transport and throttling failures."""
    body = {
        "model": model,
        "messages": [dict(message) for message in messages],
        "max_tokens": int(max_tokens),
        "temperature": float(temperature),
        "top_p": float(top_p),
    }
    payload = json.dumps(body).encode("utf-8")
    last_error: str | None = None
    for attempt in range(MAX_ATTEMPTS):
        request = urllib.request.Request(
            API_URL,
            data=payload,
            headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"},
            method="POST",
        )
        try:
            with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT) as response:
                return json.loads(response.read().decode("utf-8"))
        except urllib.error.HTTPError as error:
            detail = _redact(error.read().decode(errors="replace"))
            last_error = f"http {error.code}: {detail}"
            if error.code not in (408, 409, 429, 500, 502, 503, 504):
                return {"error": last_error, "status": error.code}
        except (urllib.error.URLError, OSError, TimeoutError, ValueError) as error:
            last_error = f"{type(error).__name__}: {_redact(error)}"
        if attempt + 1 < MAX_ATTEMPTS:
            time.sleep(min(2.0 ** attempt, 60.0))
    return {"error": last_error or "unknown transport failure"}


def row_from_payload(payload: Mapping[str, Any], task_id: str, *, model: str, max_tokens: int) -> dict[str, Any]:
    """One cache row: the answer, whatever reasoning came with it, and what the call consumed."""
    base: dict[str, Any] = {
        "task_id": task_id,
        "seed": SEED,
        "model": model,
        "max_tokens": int(max_tokens),
        "temperature": TEMPERATURE,
        "top_p": TOP_P,
    }
    if "error" in payload or "choices" not in payload:
        return {
            **base,
            "error": payload.get("error") or payload,
            "content": "",
            "reasoning_content": "",
            "finish_reason": None,
            "content_was_null": False,
            "usage": None,
            "reasoning_tokens": None,
        }
    choice = (payload.get("choices") or [{}])[0]
    message = choice.get("message") or {}
    usage = payload.get("usage") or {}
    details = usage.get("completion_tokens_details") or {}
    content = message.get("content")
    return {
        **base,
        "content": content or "",
        "reasoning_content": message.get("reasoning_content") or message.get("reasoning") or "",
        "content_was_null": content is None,
        "finish_reason": choice.get("finish_reason"),
        "usage": usage or None,
        "reasoning_tokens": details.get("reasoning_tokens"),
    }


def _cache_row_usable(row: Mapping[str, Any]) -> bool:
    """A cached row counts as done when the call itself succeeded; a model failure is still a result."""
    return bool(row.get("task_id")) and "error" not in row


def generate_split(
    split: str,
    *,
    key: str,
    model: str,
    max_tokens: int,
    concurrency: int,
    limit: int | None,
) -> tuple[list[dict[str, Any]], dict[str, Any]]:
    """Answer every task of one split once, reusing the cache, and report what the session did."""
    paths = SPLITS[split]
    dataset = _read_jsonl(paths["dataset"])
    if limit is not None:
        dataset = dataset[: int(limit)]
    cache_file = cache_path(split)
    cached = {row["task_id"]: row for row in _read_jsonl(cache_file) if _cache_row_usable(row)}
    todo = [row["task_id"] for row in dataset if row["task_id"] not in cached]
    prompts = {row["task_id"]: row["prompt"] for row in dataset}
    started = time.time()
    written = 0
    lock = threading.Lock()

    def answer(task_id: str) -> dict[str, Any]:
        payload = _post_completion(prompts[task_id], key=key, model=model, max_tokens=max_tokens)
        return row_from_payload(payload, task_id, model=model, max_tokens=max_tokens)

    if todo:
        print(f"[MG4/spark/{split}] generating {len(todo)} of {len(dataset)} completions at max_tokens={max_tokens}")
        with ThreadPoolExecutor(max_workers=max(1, concurrency)) as pool:
            futures = {pool.submit(answer, task_id): task_id for task_id in todo}
            for future in as_completed(futures):
                row = future.result()
                with lock:
                    with open(cache_file, "a", encoding="utf-8") as handle:
                        handle.write(json.dumps(row, ensure_ascii=False) + "\n")
                        handle.flush()
                    cached[row["task_id"]] = row
                    written += 1
                    if written % 10 == 0 or written == len(todo):
                        print(f"  [MG4/spark/{split}] {written}/{len(todo)} cached")
    else:
        print(f"[MG4/spark/{split}] every completion is already cached")

    rows = [cached[row["task_id"]] for row in dataset if row["task_id"] in cached]
    errors = [row for row in rows if row.get("error")]
    reasoning_tokens = [int(row.get("reasoning_tokens") or 0) for row in rows]
    completion_tokens = [
        int((row.get("usage") or {}).get("completion_tokens") or 0) for row in rows
    ]
    session = {
        "split": split,
        "tasks": len(dataset),
        "completions_this_session": written,
        "cached_reused": len(dataset) - len(todo),
        "request_errors": len(errors),
        "content_was_null": sum(1 for row in rows if row.get("content_was_null")),
        "finish_reason_length": sum(1 for row in rows if row.get("finish_reason") == "length"),
        "reasoning_tokens_total": sum(reasoning_tokens),
        "completion_tokens_total": sum(completion_tokens),
        "seconds": round(time.time() - started, 1),
        "cache_path": _relative(cache_file),
    }
    return rows, session


def grade_split(
    split: str, rows: Sequence[Mapping[str, Any]], *, model: str, limit: int | None = None
) -> dict[str, Any]:
    """Grade one split's cached answers with the unmodified evaluator, CPU only."""
    paths = SPLITS[split]
    out_dir = SPARK_DIR / split
    grader_input = out_dir / "grader_input.jsonl"
    _write_jsonl(
        grader_input,
        [
            {
                "task_id": row["task_id"],
                "seed": int(row.get("seed", SEED)),
                "content": row.get("content") or "",
                "reasoning_content": row.get("reasoning_content") or "",
                "finish_reason": row.get("finish_reason"),
            }
            for row in rows
        ],
    )
    command = [
        sys.executable,
        str(ROOT / "scripts" / "eval_solbaxbench.py"),
        "--dataset", str(paths["dataset"]),
        "--tasks-root", str(paths["tasks_root"]),
        "--output-dir", str(out_dir / "graded"),
        "--mock-responses", str(grader_input),
        "--seeds", str(SEED),
        "--model", model,
        "--concurrency", str(GRADE_CONCURRENCY),
        "--forge", str(FORGE),
        "--solc", str(SOLC),
    ]
    if limit is not None:
        command.extend(["--limit", str(limit)])
    if split not in INSPECTABLE_SPLITS:
        print(f"[MG4/spark/{split}] grading {len(rows)} completions (aggregate-only split)")
    else:
        print(f"[MG4/spark/{split}] grading {len(rows)} completions")
    proc = subprocess.run(command, cwd=str(ROOT), capture_output=True, text=True, timeout=7200)
    if proc.returncode != 0:
        raise RuntimeError(
            f"MG4 grade {split} failed:\n{proc.stdout[-1200:]}\n{proc.stderr[-1200:]}"
        )
    return json.loads((out_dir / "graded" / "summary.json").read_text(encoding="utf-8"))


def aggregate_view(summary: Mapping[str, Any], rows: Sequence[Mapping[str, Any]]) -> dict[str, Any]:
    """The evidence shape both splits share, and the only shape a held-out split may ever take.

    Rates and aggregate counts only: nothing here can carry a completion, a code block or a task-level failure reason.
    """
    aggregate = summary.get("aggregate") or {}
    counts = summary.get("counts") or {}
    truncations = sum(1 for row in rows if row.get("finish_reason") == "length")
    empty = sum(1 for row in rows if not (row.get("content") or "").strip())
    return {
        "tasks": counts.get("tasks"),
        "samples": counts.get("samples"),
        "valid_episodes": counts.get("valid_episodes"),
        "invalid_episodes": counts.get("invalid_episodes"),
        "rates": {
            name: {
                "mean": (aggregate.get(name) or {}).get("mean"),
                "std": (aggregate.get(name) or {}).get("std"),
            }
            for name in AGGREGATE_METRICS
        },
        "truncation": {
            "completions": len(rows),
            "finish_reason_length": truncations,
            "truncation_rate": round(truncations / len(rows), 6) if rows else None,
            "empty_answer_rate": round(empty / len(rows), 6) if rows else None,
            "reasoning_only_answers": sum(
                1 for row in rows if row.get("content_was_null") or (not (row.get("content") or "").strip()
                                                                    and (row.get("reasoning_content") or "").strip())
            ),
        },
        "per_family": {
            name: {
                "compile_rate": (metrics.get("compile_rate") if isinstance(metrics, Mapping) else None),
                "func_pass@1": (metrics.get("func_pass@1") if isinstance(metrics, Mapping) else None),
                "sec_pass@1": (metrics.get("sec_pass@1") if isinstance(metrics, Mapping) else None),
                "valid_episodes": (metrics.get("valid_episodes") if isinstance(metrics, Mapping) else None),
            }
            for name, metrics in (summary.get("per_archetype") or {}).items()
        },
        "per_class": {
            name: {
                "compile_rate": (metrics.get("compile_rate") if isinstance(metrics, Mapping) else None),
                "func_pass@1": (metrics.get("func_pass@1") if isinstance(metrics, Mapping) else None),
                "sec_pass@1": (metrics.get("sec_pass@1") if isinstance(metrics, Mapping) else None),
                "valid_episodes": (metrics.get("valid_episodes") if isinstance(metrics, Mapping) else None),
            }
            for name, metrics in (summary.get("per_policy_class") or {}).items()
        },
    }


def _print_rates(label: str, view: Mapping[str, Any]) -> None:
    rates = view["rates"]
    print(
        f"[MG4/spark/{label}] compile={rates['compile_rate']['mean']} abi={rates['abi_ok_rate']['mean']} "
        f"func={rates['func_pass@1']['mean']} sec={rates['sec_pass@1']['mean']} "
        f"sec_given_func={rates['sec_given_func']['mean']} trunc={view['truncation']['truncation_rate']}"
    )


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--splits", default="val,heldout", help="Comma-separated splits: val,heldout.")
    parser.add_argument("--model", default=MODEL, help="Meta API model id (default muse-spark-1.3).")
    parser.add_argument("--max-tokens", type=int, default=DEFAULT_MAX_TOKENS, help="Completion budget per task.")
    parser.add_argument("--concurrency", type=int, default=DEFAULT_CONCURRENCY, help="Concurrent API requests.")
    parser.add_argument("--limit", type=int, default=None, help="Answer at most this many tasks per split.")
    args = parser.parse_args(argv)

    splits = [name.strip() for name in str(args.splits).split(",") if name.strip()]
    unknown = [name for name in splits if name not in SPLITS]
    if unknown:
        raise SystemExit(f"unknown splits {unknown}; pinned splits are {sorted(SPLITS)}")
    if args.max_tokens < 1:
        raise SystemExit("--max-tokens must be positive")

    key = api_key()
    SPARK_DIR.mkdir(parents=True, exist_ok=True)
    MG4_DIR.mkdir(parents=True, exist_ok=True)

    evidence: dict[str, Any] = {
        "schema_version": "solbaxbench.mg4_spark_eval_ceiling.v1",
        "generated_at_utc": _utc_now(),
        "task_id": "MT4.1",
        "gate_id": "MG4",
        "model": args.model,
        "endpoint": API_URL,
        "sampling": {"temperature": TEMPERATURE, "top_p": TOP_P, "max_tokens": int(args.max_tokens), "seeds": [SEED]},
        "grader": {
            "command": "scripts/eval_solbaxbench.py (unmodified)",
            "forge": _relative(FORGE),
            "solc": _relative(SOLC),
            "concurrency": GRADE_CONCURRENCY,
        },
        "frozen_datasets": {
            name: _relative(paths["dataset"]) for name, paths in SPLITS.items()
        },
        "splits": {},
        "leakage_guard": {"inspectable_splits": list(INSPECTABLE_SPLITS), "heldout": HELDOUT_GUARD},
        "gpu_spend": {"modal_gpu_seconds": 0, "est_usd": 0.0, "note": "API credits only; no Modal container runs"},
    }

    for split in splits:
        rows, session = generate_split(
            split,
            key=key,
            model=args.model,
            max_tokens=int(args.max_tokens),
            concurrency=int(args.concurrency),
            limit=args.limit,
        )
        if not rows:
            raise RuntimeError(f"{split}: no completions are cached and none were generated")
        summary = grade_split(split, rows, model=args.model, limit=args.limit)
        view = aggregate_view(summary, rows)
        evidence["splits"][split] = {
            "dataset": _relative(SPLITS[split]["dataset"]),
            "session": session,
            **view,
        }
        _print_rates(split, view)

    _write_json(MG4_DIR / "muse_spark_1_3_eval_ceiling.json", evidence)
    val = evidence["splits"].get("val", {}).get("rates", {})
    if val:
        print(
            "[MG4/spark] ceiling locked: "
            f"val sec_pass@1={val['sec_pass@1']['mean']} func_pass@1={val['func_pass@1']['mean']} "
            f"-> gate_evidence/MG4/muse_spark_1_3_eval_ceiling.json"
        )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
