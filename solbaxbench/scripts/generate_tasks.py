"""Draft neutral task briefs with OpenAI and prepare reviewed local packages."""

import argparse
from collections import Counter
from decimal import Decimal
import hashlib
import http.client
import json
import os
from pathlib import Path
import re

if __package__:
    from .prompt_contract import lint_prompt
    from .task_package import load_split, load_task, package_paths
    from .verify_gold_gate import MIN_COUNTS, write_json
else:
    from prompt_contract import lint_prompt
    from task_package import load_split, load_task, package_paths
    from verify_gold_gate import MIN_COUNTS, write_json


MODEL = "gpt-6.1-terra"
BRIEF_FIELDS = ("title", "functional_spec", "defensive_property")
SOURCE_IDS = (
    "https://huggingface.co/datasets/pranay5255/smart-contract-vulnerability-benchmarks/tree/e3525c2c663f95c1a039b30d15b4996377d882ad",
    "https://huggingface.co/datasets/LogicStar/BaxBench/tree/f137be64a56f2e37aa218d97790f6525ca743f1f",
)


def api_key(env_file: Path) -> str:
    if key := os.environ.get("OPENAI_API_KEY"):
        return key
    if env_file.is_file():
        match = re.search(
            r"(?m)^[ \t]*(?:export[ \t]+)?OPENAI_API_KEY[ \t]*=[ \t]*([^\r\n#]+)",
            env_file.read_text(encoding="utf-8"),
        )
        if match and (key := match[1].strip().strip("\"'")):
            return key
    raise ValueError("OPENAI_API_KEY is missing from the environment and local .env.")


def _request_briefs(archetype: dict, count: int, key: str, existing_titles: tuple[str, ...]) -> dict:
    schema = {
        "type": "object",
        "properties": {
            "briefs": {
                "type": "array",
                "items": {
                    "type": "object",
                    "properties": {field: {"type": "string"} for field in BRIEF_FIELDS},
                    "required": list(BRIEF_FIELDS),
                    "additionalProperties": False,
                },
            }
        },
        "required": ["briefs"],
        "additionalProperties": False,
    }
    payload = {
        "model": MODEL,
        "store": False,
        "reasoning": {"effort": "none"},
        "max_output_tokens": 400 + 320 * count,
        "input": (
            f"Draft exactly {count} original English task briefs for a standalone Solidity benchmark. "
            f"Contract family: {archetype['description']} "
            "Preserve the family’s normal Solidity interactions, including asset or interface behavior where relevant. "
            "Vary state transitions and supported operations across briefs. For each, provide a short title, a specification "
            "of ordinary supported operations, expected events and boundary behavior, and one plain-English "
            "property such as bookkeeping consistency, a fixed bound, or preservation of unaffected state. "
            "The properties must be observable through legitimate operations. Write prose only. "
            "Use fictional examples and omit real protocols, addresses, source code, adversarial scenarios "
            "and security jargon. "
            f"Choose titles and scenarios distinct from these existing briefs: {', '.join(existing_titles) or 'none'}."
        ),
        "text": {"format": {"type": "json_schema", "name": "solbax_task_briefs", "strict": True, "schema": schema}},
    }
    conn = http.client.HTTPSConnection("api.openai.com", timeout=60)
    try:
        conn.request(
            "POST", "/v1/responses", body=json.dumps(payload),
            headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"},
        )
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError(f"OpenAI Responses API returned HTTP {response.status}.")
        return json.load(response)
    finally:
        conn.close()


def draft_briefs(
    archetype: dict,
    count: int,
    output: Path,
    env_file: Path,
    *,
    existing_titles: tuple[str, ...] = (),
) -> None:
    if not 1 <= count <= 10:
        raise ValueError("Request 1–10 briefs per batch.")
    if output.exists():
        raise ValueError("The draft output already exists.")
    response = _request_briefs(archetype, count, api_key(env_file), existing_titles)
    if response["status"] != "completed":
        raise ValueError("OpenAI did not complete the brief batch.")
    content = [item["text"] for message in response["output"] if message["type"] == "message"
               for item in message["content"] if item["type"] == "output_text"]
    if len(content) != 1:
        raise ValueError("OpenAI did not return a structured brief batch.")
    briefs = json.loads(content[0])["briefs"]
    if len(briefs) != count:
        raise ValueError(f"Expected {count} briefs and received {len(briefs)}.")
    titles = {title.strip().casefold() for title in existing_titles}
    for brief in briefs:
        for field in BRIEF_FIELDS:
            value = brief[field]
            if not isinstance(value, str) or not value.strip() or re.search(r"```|</?CODE>|https?://", value, re.I):
                raise ValueError(f"Unexpected content in draft field {field}.")
            lint_prompt(value)
        title = brief["title"].strip().casefold()
        if title in titles:
            raise ValueError("OpenAI returned a duplicate brief title.")
        titles.add(title)
    usage = response["usage"]
    # Uncached list rate for both token counts is a conservative estimate.
    cost = Decimal(usage["input_tokens"] + 5 * usage["output_tokens"]) / Decimal(1_000_000)
    write_json(output, {
        "archetype": archetype["archetype_id"],
        "provider": "OpenAI",
        "model": response["model"],
        "response_id": response["id"],
        "usage": usage,
        "estimated_cost_usd": str(cost),
        "briefs": briefs,
    })


def draft_frozen_split(assignments: dict[str, dict], directory: Path, env_file: Path) -> dict:
    """Top up each family to its frozen target. Prior successful drafts are reused."""
    titles = {name: [] for name in assignments}
    for path in sorted(directory.glob("*.json")):
        batch = json.loads(path.read_text(encoding="utf-8"))
        titles[batch["archetype"]].extend(brief["title"] for brief in batch["briefs"])

    failures = {}
    for name, archetype in assignments.items():
        target = archetype["target_task_count"]
        while len(titles[name]) < target:
            existing = tuple(titles[name])
            count = min(target - len(existing), 10)
            suffix = f"-{len(existing) + 1:02d}-{len(existing) + count:02d}" if existing else ""
            output = directory / f"{name}{suffix}.json"
            try:
                draft_briefs(archetype, count, output, env_file, existing_titles=existing)
            except (OSError, ValueError, KeyError) as error:
                failures[name] = str(error)
                print(f"{name}: draft batch incomplete ({error})", flush=True)
                break
            batch = json.loads(output.read_text(encoding="utf-8"))
            titles[name].extend(brief["title"] for brief in batch["briefs"])
            print(f"{name}: {len(titles[name])}/{target} briefs", flush=True)
    return {
        "brief_counts": {name: len(items) for name, items in titles.items()},
        "failures": failures,
    }


SYNTHESIS_RUN_LOGS = (
    ("synthesis_pass_1", Path("/tmp/opencode/synth_mix_pass1.log")),
    ("synthesis_pass_2", Path("/tmp/opencode/synth_mix_pass2.log")),
)
UNMETERED_PILOTS = (
    {
        "provider": "Mistral",
        "models": ["mistral-large-4-0", "vibe"],
        "reason": "Pilot batches recorded package outcomes only; no per-row token counts were metered.",
        "status": "unmetered",
    },
)


def _run_log_totals(path: Path) -> dict | None:
    """Read the final JSON summary line the synthesis runner writes for one run."""
    if not path.is_file():
        return None
    for line in reversed(path.read_text(encoding="utf-8").splitlines()):
        line = line.strip()
        if not line.startswith("{"):
            continue
        try:
            payload = json.loads(line)
        except json.JSONDecodeError:
            continue
        if {"admitted", "usage", "cost"} <= set(payload):
            return payload
    return None


def _cost_reconciliation(manifest_path: Path, briefs_cost: Decimal, brief_batches: int) -> dict:
    """Create or read the per-run spend reconciliation beside this manifest.

    Recorded run totals are provider-metered spend. Early pilot batches metered no
    per-row token counts, so the reconciled total is a documented lower bound and is
    never reported as zero.
    """
    path = manifest_path.parent / "synthesis_cost_reconciliation.json"
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))

    summary_path = manifest_path.parent / "synthesis_summary.json"
    summary = json.loads(summary_path.read_text(encoding="utf-8")) if summary_path.is_file() else {}
    runs: list[dict] = []
    synthesis_cost = Decimal(0)
    totals = {"calls": 0, "prompt_tokens": 0, "completion_tokens": 0}
    for name, log_path in SYNTHESIS_RUN_LOGS:
        recorded = _run_log_totals(log_path)
        if recorded is not None:
            usage = recorded["usage"]
            cost = Decimal(str(recorded["cost"]))
            runs.append({
                "run": name,
                "log": log_path.as_posix(),
                "source": "run log final summary line",
                "admitted": recorded["admitted"],
                "failed": recorded["failed"],
                "usage": {key: usage.get(key, 0) for key in totals},
                "estimated_cost_usd": str(cost),
            })
        elif summary:
            cost = Decimal(str(summary["estimated_cost_usd"]))
            usage = summary["usage"]
            runs.append({
                "run": name,
                "log": log_path.as_posix(),
                "source": "synthesis_summary.json (run log not present; recorded total reused)",
                "admitted": summary["admitted"],
                "failed": summary["failed"],
                "usage": {key: usage.get(key, 0) for key in totals},
                "estimated_cost_usd": str(cost),
            })
        else:
            continue
        synthesis_cost += cost
        for key in totals:
            totals[key] += usage.get(key, 0)
    runs.append({
        "run": "task_briefs",
        "log": (manifest_path.parent / "briefs").as_posix(),
        "source": "per-batch OpenAI response usage",
        "batches": brief_batches,
        "estimated_cost_usd": str(briefs_cost),
    })
    payload = {
        "schema_version": "solbaxbench.synthesis_cost_reconciliation.v1",
        "cost_status": "partial_lower_bound",
        "note": (
            "Only metered spend is recorded here. The early mistral-large-4-0 and vibe pilot batches "
            "did not meter per-row token counts, so their spend is excluded and the reconciled total is a "
            "documented lower bound rather than a complete accounting. Task briefs are reported separately "
            "from benchmark package synthesis."
        ),
        "currency": "USD",
        "benchmark_synthesis_cost_usd": str(synthesis_cost),
        "briefs_cost_usd": str(briefs_cost),
        "reconciled_total_usd": str(synthesis_cost + briefs_cost),
        "usage": totals,
        "runs": runs,
        "unmetered": [dict(entry) for entry in UNMETERED_PILOTS],
    }
    write_json(path, payload)
    return payload


def _synthesis_log_summary(manifest_path: Path) -> dict | None:
    """Summarize the benchmark synthesis log and its reconciled, metered spend."""
    log_path = manifest_path.parent / "synthesis_log.jsonl"
    if not log_path.is_file():
        return None
    admitted = 0
    failed = 0
    models = set()
    for line in log_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        entry = json.loads(line)
        if entry.get("status") == "admitted":
            admitted += 1
            gm = entry.get("generator_model") or f"{entry.get('provider', 'Mistral')}: {entry.get('model', 'mistral-large-4-0')}"
            models.add(gm)
        elif entry.get("status") == "failed":
            failed += 1
    reconciliation = _cost_reconciliation(manifest_path, _briefs_cost(manifest_path), _brief_batch_count(manifest_path))
    return {
        "log": log_path.as_posix(),
        "providers": sorted({m.split(":", 1)[0].strip() for m in models}) or ["Mistral"],
        "models": sorted(models) or ["Mistral: mistral-large-4-0"],
        "admitted_packages": admitted,
        "failed_packages": failed,
        "usage": reconciliation["usage"],
        "estimated_cost_usd": reconciliation["benchmark_synthesis_cost_usd"],
        "cost_status": reconciliation["cost_status"],
        "cost_reconciliation": (manifest_path.parent / "synthesis_cost_reconciliation.json").as_posix(),
        "cost_assumption": "per-run recorded totals; unmetered pilot batches are excluded, so the total is a lower bound",
    }


def _briefs_cost(manifest_path: Path) -> Decimal:
    total = Decimal(0)
    for path in sorted((manifest_path.parent / "briefs").glob("*.json")):
        total += Decimal(str(json.loads(path.read_text(encoding="utf-8"))["estimated_cost_usd"]))
    return total


def _brief_batch_count(manifest_path: Path) -> int:
    return len(list((manifest_path.parent / "briefs").glob("*.json")))


def prepare_packages(tasks_root: Path, split: Path, manifest_path: Path) -> dict:
    assignments = load_split(split)
    tasks = [load_task(path, assignments, render=True) for path in package_paths(tasks_root)]
    count_by_family = Counter(
        task.spec["archetype"] for task in tasks if task.spec.get("corpus_role", "smoke") == "benchmark"
    )
    count_by_split = Counter(
        task.spec["split"] for task in tasks if task.spec.get("corpus_role", "smoke") == "benchmark"
    )
    if len({task.spec["task_id"] for task in tasks}) != len(tasks):
        raise ValueError("Duplicate task IDs.")
    batches = []
    briefs_by_path = {}
    for path in sorted((manifest_path.parent / "briefs").glob("*.json")):
        batch = json.loads(path.read_text(encoding="utf-8"))
        briefs_by_path[path.resolve()] = batch
        batches.append({
            "path": path.as_posix(),
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
            **{name: batch[name] for name in ("provider", "model", "response_id", "usage", "estimated_cost_usd")},
        })
    for task in tasks:
        if source := task.spec.get("brief_source"):
            batch = briefs_by_path[Path(source["path"]).resolve()]
            if (
                source["title"] not in {brief["title"] for brief in batch["briefs"]}
                or task.spec["archetype"] != batch["archetype"]
                or source.get("model", task.spec["generator_model"]) != f"{batch['provider']}: {batch['model']}"
            ):
                raise ValueError(f"Brief provenance does not match package {task.spec['task_id']}.")
    task_models = sorted({task.spec["generator_model"] for task in tasks})
    synthesis = _synthesis_log_summary(manifest_path)
    briefs_cost = sum((Decimal(row["estimated_cost_usd"]) for row in batches), Decimal(0))
    reconciliation = _cost_reconciliation(manifest_path, briefs_cost, len(batches))
    manifest = {
        "schema_version": "solbaxbench.generation_manifest.v1",
        "status": "GENERATED" if all(
            count_by_split[name] >= floor for name, floor in MIN_COUNTS.items()
        ) else "IN_PROGRESS",
        "synthesis_provider": "OpenAI",
        "generated_with": sorted({f"{row['provider']}: {row['model']}" for row in batches} | set(task_models)),
        "benchmark_synthesis": synthesis,
        "cost_reconciliation": {
            "path": (manifest_path.parent / "synthesis_cost_reconciliation.json").as_posix(),
            "cost_status": reconciliation["cost_status"],
            "note": reconciliation["note"],
            "benchmark_synthesis_cost_usd": reconciliation["benchmark_synthesis_cost_usd"],
            "briefs_cost_usd": reconciliation["briefs_cost_usd"],
            "reconciled_total_usd": reconciliation["reconciled_total_usd"],
            "unmetered": reconciliation["unmetered"],
        },
        "benchmark_inspiration": {"use": "Task structure and coverage metadata", "sources": list(SOURCE_IDS)},
        "brief_batches": batches,
        "benchmark_counts_by_split": {name: count_by_split[name] for name in MIN_COUNTS},
        "estimated_api_cost_usd": str(briefs_cost + Decimal(reconciliation["benchmark_synthesis_cost_usd"])),
        "estimated_api_cost_status": reconciliation["cost_status"],
        "tasks": [
            {
                "task_id": task.spec["task_id"],
                "split": task.spec["split"],
                "corpus_role": task.spec.get("corpus_role", "smoke"),
                "generator_model": task.spec["generator_model"],
                "brief_source": task.spec.get("brief_source"),
                "package_sha256": task.sha256,
            }
            for task in tasks
        ],
    }
    write_json(manifest_path, manifest)
    return manifest


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--tasks-root", type=Path, default=Path("tasks"))
    parser.add_argument("--manifest", type=Path, default=Path("gate_evidence/G2/generation_manifest.json"))
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--draft-archetype", help="Request prose briefs for this family before authoring packages.")
    mode.add_argument("--draft-frozen-split", action="store_true", help="Top up all frozen families to their brief targets.")
    parser.add_argument("--count", type=int, default=1)
    parser.add_argument("--env", type=Path, default=Path(".env"))
    args = parser.parse_args()
    failures = {}
    try:
        if args.draft_archetype is not None:
            archetype = load_split(args.split)[args.draft_archetype]
            destination = args.manifest.parent / "briefs" / f"{args.draft_archetype}.json"
            draft_briefs(archetype, args.count, destination, args.env)
        elif args.draft_frozen_split:
            api_key(args.env)
            result = draft_frozen_split(load_split(args.split), args.manifest.parent / "briefs", args.env)
            failures = result["failures"]
            write_json(args.manifest.parent / "brief_generation_report.json", result)
        manifest = prepare_packages(args.tasks_root, args.split, args.manifest)
    except (OSError, ValueError, KeyError) as error:
        parser.exit(1, f"{error}\n")
    print(json.dumps({"status": manifest["status"], "package_count": len(manifest["tasks"])}))
    raise SystemExit(1 if failures else 0)
