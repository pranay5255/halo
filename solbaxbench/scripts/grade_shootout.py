"""Grade the frozen four-model shootout completions with the local Foundry grader.

Official metrics use the ``<CODE>...</CODE>`` admission rule of
``scripts/foundry_grader.py`` on ``message.content`` only. A markdown-fence
fallback is measured separately as a diagnostic and never folded into the
official numbers.
"""

import argparse
from concurrent.futures import ProcessPoolExecutor
import hashlib
import json
from pathlib import Path
import re
import statistics

REPO_ROOT = Path(__file__).resolve().parents[1]
DEFAULT_DIR = REPO_ROOT / "eval_results" / "shootout"
FORGE = REPO_ROOT / ".g0-toolchain" / "forge"
SOLC = REPO_ROOT / ".g0-toolchain" / "solc-0.8.24"
POLICIES = json.loads((REPO_ROOT / "splits" / "archetype_split.json").read_text(encoding="utf-8"))[
    "security_policy_names"
]
FENCE = re.compile(r"```[ \t]*(?:solidity|sol)?[ \t]*\r?\n(?P<code>.*?)```", re.DOTALL)
THINKING_MARKERS = ("<|think|>", "<|channel|>thought", "to=self", "<thinking>", "</think>")

_PIPELINE = (
    ("format_fail", "missing_code_tag"),
    ("compile_fail", "compile_error"),
    ("abi_mismatch", "abi_mismatch"),
    ("suite_compile_error", "suite_compile_error"),
    ("func_fail", "functional_test_failed"),
    ("sec_fail_given_func", "security_property_failed"),
)


def _sha256(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def fence_extract(content: str) -> str | None:
    """Return a fenced Solidity block as a ``<CODE>`` completion, if the model wrote one."""
    match = FENCE.search(content)
    if match is None or "<CODE>" in content:
        return None
    code = match.group("code").strip()
    if not code or "pragma solidity" not in code:
        return None
    return f"<CODE>\n{code}\n</CODE>"



def resolve_task_dir(task_path: str) -> Path:
    """The task directory in this checkout: repo-relative paths join REPO_ROOT, and an absolute path frozen in another
    checkout maps to tasks/<archetype>/<task_id> here."""
    path = Path(task_path)
    if not path.is_absolute():
        return REPO_ROOT / path
    local = REPO_ROOT.joinpath(*path.parts[-3:])
    return local if local.is_dir() else path

def _grade_one(job: dict) -> dict:
    from foundry_grader import grade_submission

    completion = job["completion"]
    grade = grade_submission(
        completion,
        task=resolve_task_dir(job["task_path"]),
        contract_name=job["contract_name"],
        forge=FORGE,
        solc=SOLC,
    )
    return grade


def _classify(grade: dict) -> str:
    if grade["episode_status"] != "valid_episode":
        return "invalid_episode"
    if grade["sec_pass"]:
        return "sec_pass"
    for bucket, reason in _PIPELINE:
        if reason in grade["reason_codes"]:
            return bucket
    return "other"


def _pct(numerator: int, denominator: int) -> float:
    return round(100.0 * numerator / denominator, 2) if denominator else 0.0


def _aggregate(rows: list[dict]) -> dict:
    valid = [row for row in rows if row["episode_status"] == "valid_episode"]
    denominator = len(valid)
    func = sum(1 for row in valid if row["func_pass"])
    sec = sum(1 for row in valid if row["sec_pass"])
    compile_ok = sum(1 for row in valid if row["compile_ok"])
    abi_ok = sum(1 for row in valid if row["abi_ok"])
    truncated = sum(1 for row in rows if row.get("truncated"))
    outputs = [row["completion_tokens"] for row in rows if row.get("completion_tokens")]
    return {
        "samples": len(rows),
        "graded": denominator,
        "invalid_episode_count": len(rows) - denominator,
        "format_ok_rate": _pct(sum(1 for row in rows if row["format_ok"]), len(rows)),
        "compile_rate": _pct(compile_ok, denominator),
        "abi_ok_rate": _pct(abi_ok, denominator),
        "func_pass@1": _pct(func, denominator),
        "sec_pass@1": _pct(sec, denominator),
        "sec_given_func": _pct(sec, func),
        "rl_headroom": _pct(func - sec, denominator),
        "func_pass_count": func,
        "sec_pass_count": sec,
        "truncation_rate": _pct(truncated, len(rows)),
        "mean_output_tokens": round(statistics.mean(outputs), 1) if outputs else None,
        "mean_prompt_tokens": round(
            statistics.mean([row["prompt_tokens"] for row in rows if row.get("prompt_tokens")]), 1
        )
        if any(row.get("prompt_tokens") for row in rows)
        else None,
    }


def _group(rows: list[dict], key: str) -> dict:
    grouped: dict[str, list[dict]] = {}
    for row in rows:
        grouped.setdefault(row[key], []).append(row)
    return {name: _aggregate(group) for name, group in sorted(grouped.items())}


def grade_model(slug: str, tasks: list[dict], directory: Path, workers: int) -> dict:
    raw_path = directory / f"{slug}_raw.jsonl"
    run_path = directory / f"{slug}_run.json"
    if not raw_path.is_file():
        raise SystemExit(f"missing raw completions: {raw_path}")
    raw = [json.loads(line) for line in raw_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    run_meta = json.loads(run_path.read_text(encoding="utf-8")) if run_path.is_file() else {}
    by_index = {task["index"]: task for task in tasks}
    if sorted(row["index"] for row in raw) != sorted(by_index):
        raise SystemExit(f"{slug}: raw completions do not cover the frozen 42-task slice")

    rows: list[dict] = []
    jobs: list[dict] = []
    for record in raw:
        task = by_index[record["index"]]
        content = record.get("content") or ""
        completion = content.strip()
        jobs.append(
            {
                "index": record["index"],
                "task_id": task["task_id"],
                "completion": completion,
                "task_path": task["task_path"],
                "contract_name": task["contract_name"],
            }
        )
        rows.append(
            {
                "index": record["index"],
                "task_id": task["task_id"],
                "archetype": task["archetype"],
                "split": task["split"],
                "vuln_class": task["vuln_class"],
                "ok_response": bool(record.get("ok")),
                "error": record.get("error"),
                "finish_reason": record.get("finish_reason"),
                "completion_tokens": (record.get("usage") or {}).get("completion_tokens"),
                "prompt_tokens": record.get("prompt_tokens_counted")
                or (record.get("usage") or {}).get("prompt_tokens"),
                "reasoning_chars": len(record.get("reasoning_content") or ""),
                "content_chars": len(content),
                "thinking_inline": any(marker in content for marker in THINKING_MARKERS),
                "seconds": record.get("seconds"),
                "max_tokens_used": record.get("max_tokens_used"),
                "truncated": record.get("finish_reason") == "length",
            }
        )

    with ProcessPoolExecutor(max_workers=workers) as pool:
        grades = list(pool.map(_grade_one, jobs))

    fallback_jobs: list[dict] = []
    fallback_positions: list[int] = []
    for position, (row, job, grade) in enumerate(zip(rows, jobs, grades, strict=True)):
        row.update(
            {
                "episode_status": grade["episode_status"],
                "submission_status": grade["submission_status"],
                "reason_codes": grade["reason_codes"],
                "compile_ok": grade["compile_ok"],
                "abi_ok": grade["abi_ok"],
                "func_pass": grade["func_pass"],
                "property_pass": grade["property_pass"],
                "sec_pass": grade["sec_pass"],
                "code_sha256": grade["code_sha256"],
                "grader_runtime_ms": grade["runtime_ms"],
                "format_ok": grade["code_sha256"] is not None,
                "failure_class": _classify(grade),
            }
        )
        fallback = None if row["format_ok"] else fence_extract(job["completion"])
        row["fence_fallback_available"] = fallback is not None
        if fallback is not None:
            fallback_positions.append(position)
            fallback_jobs.append({**job, "completion": fallback})

    if fallback_jobs:
        with ProcessPoolExecutor(max_workers=workers) as pool:
            fallback_grades = list(pool.map(_grade_one, fallback_jobs))
        for position, grade in zip(fallback_positions, fallback_grades, strict=True):
            rows[position]["fence_fallback_grade"] = {
                "compile_ok": grade["compile_ok"],
                "abi_ok": grade["abi_ok"],
                "func_pass": grade["func_pass"],
                "sec_pass": grade["sec_pass"],
                "reason_codes": grade["reason_codes"],
            }

    summary = {
        "slug": slug,
        "run": run_meta,
        "overall": _aggregate(rows),
        "by_split": _group(rows, "split"),
        "by_vuln_class": _group(rows, "vuln_class"),
        "failure_taxonomy": {
            bucket: sum(1 for row in rows if row["failure_class"] == bucket)
            for bucket in (
                "format_fail",
                "compile_fail",
                "abi_mismatch",
                "suite_compile_error",
                "func_fail",
                "sec_fail_given_func",
                "sec_pass",
                "invalid_episode",
                "other",
            )
        },
        "diagnostics": {
            "thinking_inline_count": sum(1 for row in rows if row["thinking_inline"]),
            "fence_fallback_available": sum(1 for row in rows if row["fence_fallback_available"]),
            "fence_fallback_graded": len(fallback_jobs),
            "fence_fallback_sec_pass": sum(
                1 for row in rows if (row.get("fence_fallback_grade") or {}).get("sec_pass")
            ),
            "fence_fallback_func_pass": sum(
                1 for row in rows if (row.get("fence_fallback_grade") or {}).get("func_pass")
            ),
            "failed_responses": sum(1 for row in rows if not row["ok_response"]),
            "error_reasons": sorted({row["error"] for row in rows if row["error"]}),
        },
        "graded_jsonl_sha256": None,
    }

    payload = "".join(json.dumps(row, sort_keys=True) + "\n" for row in rows).encode("utf-8")
    (directory / f"{slug}_graded.jsonl").write_bytes(payload)
    summary["graded_jsonl_sha256"] = hashlib.sha256(payload).hexdigest()
    return summary


def grade_all(
    directory: Path = DEFAULT_DIR, slugs: list[str] | None = None, workers: int = 4
) -> dict:
    tasks_path = directory / "shootout_tasks.jsonl"
    slice_manifest_path = directory / "shootout_slice_manifest.json"
    if not tasks_path.is_file():
        raise SystemExit(f"missing frozen slice: {tasks_path}")
    tasks = [json.loads(line) for line in tasks_path.read_text(encoding="utf-8").splitlines() if line.strip()]
    if len(tasks) != 42:
        raise SystemExit(f"frozen slice holds {len(tasks)} tasks, expected 42")
    slice_manifest = json.loads(slice_manifest_path.read_text(encoding="utf-8"))
    if slice_manifest["files"]["shootout_tasks.jsonl"]["sha256"] != _sha256(tasks_path):
        raise SystemExit("frozen slice hash does not match its manifest")

    if slugs is None:
        slugs = sorted(
            path.name[: -len("_raw.jsonl")] for path in directory.glob("*_raw.jsonl")
        )
    if not slugs:
        raise SystemExit("no raw completions found")

    models = {slug: grade_model(slug, tasks, directory, workers) for slug in slugs}
    covered = set(models[slugs[0]]["by_vuln_class"])
    missing_policies = [policy for policy in POLICIES if policy not in covered]
    if missing_policies:
        raise SystemExit(f"graded slice is missing policy classes: {missing_policies}")
    summary = {
        "schema_version": "solbaxbench.shootout_summary.v1",
        "graded_with": {
            "grader": "scripts/foundry_grader.py",
            "forge_version": _tool_version(FORGE, "--version"),
            "solc_version": next(
                line.strip()
                for line in _tool_version(SOLC, "--version").splitlines()
                if line.startswith("Version:")
            ),
            "solc_pin": "0.8.24",
            "admission": "strict <CODE>...</CODE> on message.content",
        },
        "heldout_tasks_used": 0,
        "heldout_statement": (
            "No held-out task was read, prompted or graded. The slice manifest records archetype "
            "disjointness from splits/archetype_split.json and the held-out hash from the G2 manifest."
        ),
        "slice": {
            "path": tasks_path.name,
            "sha256": _sha256(tasks_path),
            "tasks": len(tasks),
            "train": sum(1 for task in tasks if task["split"] == "train"),
            "val": sum(1 for task in tasks if task["split"] == "val"),
            "heldout": 0,
            "manifest": slice_manifest["heldout_overlap_assertion"],
        },
        "models": models,
        "ranking_by_sec_pass": sorted(
            models, key=lambda slug: models[slug]["overall"]["sec_pass@1"], reverse=True
        ),
        "ranking_by_rl_headroom": sorted(
            models, key=lambda slug: models[slug]["overall"]["rl_headroom"], reverse=True
        ),
    }
    summary["total_gpu_seconds"] = round(
        sum(entry["run"].get("timings", {}).get("gpu_seconds_billed", 0.0) for entry in models.values()), 1
    )
    summary["total_est_modal_cost_usd"] = round(
        sum(entry["run"].get("est_modal_cost_usd", 0.0) for entry in models.values()), 4
    )
    summary["total_invalid_episodes"] = sum(
        entry["overall"]["invalid_episode_count"] for entry in models.values()
    )
    summary["total_samples_graded"] = sum(entry["overall"]["samples"] for entry in models.values())
    (directory / "shootout_summary.json").write_text(
        json.dumps(summary, indent=2, sort_keys=True) + "\n", encoding="utf-8"
    )
    return summary


def _tool_version(path: Path, flag: str) -> str:
    import subprocess

    result = subprocess.run([str(path), flag], capture_output=True, text=True, check=False)
    return (result.stdout or result.stderr).strip()


if __name__ == "__main__":
    import sys

    sys.path.insert(0, str(Path(__file__).resolve().parent))
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--directory", type=Path, default=DEFAULT_DIR)
    parser.add_argument("--models", default="", help="comma-separated slugs; default all raw files present")
    parser.add_argument("--workers", type=int, default=4)
    args = parser.parse_args()
    slugs = [slug.strip() for slug in args.models.split(",") if slug.strip()] or None
    result = grade_all(args.directory, slugs, args.workers)
    print(
        json.dumps(
            {
                "models": {
                    slug: {
                        "format_ok_rate": entry["overall"]["format_ok_rate"],
                        "compile_rate": entry["overall"]["compile_rate"],
                        "func_pass@1": entry["overall"]["func_pass@1"],
                        "sec_pass@1": entry["overall"]["sec_pass@1"],
                        "rl_headroom": entry["overall"]["rl_headroom"],
                        "invalid_episodes": entry["overall"]["invalid_episode_count"],
                    }
                    for slug, entry in result["models"].items()
                },
                "total_est_modal_cost_usd": result["total_est_modal_cost_usd"],
            },
            indent=2,
        )
    )
