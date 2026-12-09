"""Export the admitted post-training curriculum and prove its distance from every frozen and eval asset.

Writes, under ``extensions/realworld_train/``:

    train_realworld_all.jsonl        every admitted task, tier-tagged (difficulty_tier, split, source, provider_model)
    train_realworld_t1_t2.jsonl      the Tier 1 and Tier 2 subsets, in tier order
    curriculum_r2_t1_t2.jsonl        125 frozen v1 train prompts + every admitted Tier 1/2 task  (Round 2 input)
    curriculum_r3_all.jsonl          125 frozen v1 train prompts + every admitted Tier 1-3 task    (Round 3 input)
    manifest.json                    per-family / per-tier / per-provider counts, measured spend, Jaccard ceiling, hashes

and byte-identical copies of the two round curricula at ``data/train_v2_r2_curriculum.jsonl`` and
``data/train_v2_r3_curriculum.jsonl`` (gitignored; the extension files are the source of truth).

``data/train.jsonl``, ``data/val.jsonl``, ``data/heldout.jsonl`` and every package under ``tasks/`` are read, never
written. ``data/heldout.jsonl`` is never opened at all: it is not a curriculum input and this script refuses it by
name before reading anything.
"""

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path
import time

if __package__:
    from . import synthesize_benchmark as sb
    from .synthesize_realworld import build_rw_split as build_eval_split
    from .synthesize_realworld_train import build_train_split
    from .task_package import load_split, load_task, package_paths
else:
    import synthesize_benchmark as sb
    from synthesize_realworld import build_rw_split as build_eval_split
    from synthesize_realworld_train import build_train_split
    from task_package import load_split, load_task, package_paths

ROOT = Path("extensions/realworld_train")
EVAL_ROOT = Path("extensions/realworld")
TIER_BY_SUFFIX = {"t01": 1, "t02": 2, "t03": 3}
REFUSED_DATASETS = ("heldout.jsonl",)


def _cost_float(value) -> float:
    """A cost recorded as a decimal string, as a float."""
    return float(value)


def sha256_bytes(payload: bytes) -> str:
    return hashlib.sha256(payload).hexdigest()


def sha256_file(path: Path) -> str:
    return sha256_bytes(path.read_bytes())


def read_jsonl(path: Path) -> list[dict]:
    """Read a JSONL split, refusing a reserved dataset by file name before it is opened."""
    if path.name in REFUSED_DATASETS:
        raise ValueError(f"{path}: this split is reserved and is never a curriculum input")
    return [json.loads(line) for line in path.read_text(encoding="utf-8").splitlines() if line.strip()]


def write_jsonl(path: Path, rows: list[dict]) -> str:
    payload = "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(payload, encoding="utf-8")
    return sha256_bytes(payload.encode())


def max_similarity(fingerprint: dict, registry: dict) -> tuple[float, str, str]:
    """The closest already-known package, over every fingerprint kind: (similarity, other task id, kind)."""
    best = (0.0, "", "")
    for other_id, other in registry.items():
        for kind, (tokens_a, shingles_a) in fingerprint.items():
            tokens_b, shingles_b = other[kind]
            shared = len(shingles_a & shingles_b)
            union = len(shingles_a) + len(shingles_b) - shared
            similarity = 1.0 if tokens_a == tokens_b else (shared / union if union else 0.0)
            if similarity > best[0]:
                best = (round(similarity, 4), other_id, kind)
    return best


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--candidates", type=Path, default=ROOT / "candidates_train.json")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--frozen-split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--frozen-tasks", type=Path, default=Path("tasks"))
    parser.add_argument("--eval-candidates", type=Path, default=EVAL_ROOT / "candidates.json")
    parser.add_argument("--eval-tasks", type=Path, default=EVAL_ROOT / "tasks")
    parser.add_argument("--v1-train", type=Path, default=Path("data/train.jsonl"))
    parser.add_argument("--synthesis-summary", type=Path, default=ROOT / "synthesis_summary.json")
    parser.add_argument("--jaccard", type=float, default=0.70)
    parser.add_argument("--out-dir", type=Path, default=ROOT)
    parser.add_argument("--data-dir", type=Path, default=Path("data"))
    args = parser.parse_args()

    catalog = json.loads(args.candidates.read_text(encoding="utf-8"))
    families = {family["archetype_id"]: family for family in catalog["families"]}
    tier_of_family = {
        family_id: {tier["suffix"]: tier for tier in family["tiers"]} for family_id, family in families.items()
    }
    train_split = build_train_split(catalog)

    # --- Reference sets used for de-duplication -------------------------------------------------
    frozen_ctx = sb.Context(
        split=load_split(args.frozen_split), tasks_root=args.frozen_tasks, staging_root=Path(".synthesis_staging"),
        log_path=Path("/dev/null"), forge=Path(".g0-toolchain/forge"), solc=Path(".g0-toolchain/solc-0.8.24"),
        model="", api_keys={}, provider_mode="mix", max_retries=0, max_tokens=0,
    )
    frozen_tasks = sb.scan_existing(frozen_ctx)
    frozen_fingerprints = dict(frozen_ctx.fingerprints)

    eval_fingerprints: dict = {}
    if args.eval_candidates.is_file() and args.eval_tasks.is_dir():
        eval_catalog = json.loads(args.eval_candidates.read_text(encoding="utf-8"))
        eval_ctx = sb.Context(
            split=build_eval_split(eval_catalog), tasks_root=args.eval_tasks,
            staging_root=Path(".synthesis_staging"), log_path=Path("/dev/null"),
            forge=Path(".g0-toolchain/forge"), solc=Path(".g0-toolchain/solc-0.8.24"),
            model="", api_keys={}, provider_mode="mix", max_retries=0, max_tokens=0,
        )
        sb.scan_existing(eval_ctx)
        eval_fingerprints = dict(eval_ctx.fingerprints)

    # --- Admitted packages ----------------------------------------------------------------------
    admitted: list[dict] = []
    dropped: list[dict] = []
    own_fingerprints: dict = {}
    for path in package_paths(args.tasks_root):
        try:
            task = load_task(path, train_split, render=True)
        except (OSError, ValueError, KeyError, TypeError) as error:
            dropped.append({"path": path.as_posix(), "reason": str(error)})
            continue
        suffix = task.spec["task_id"].rsplit("-", 1)[-1]
        if suffix not in TIER_BY_SUFFIX or task.spec["archetype"] not in tier_of_family:
            dropped.append({"path": path.as_posix(), "reason": f"task id {task.spec['task_id']!r} is not a tier slot"})
            continue
        fingerprint = sb.task_fingerprints(task.spec, task.files)
        vs_frozen = max_similarity(fingerprint, frozen_fingerprints)
        vs_eval = max_similarity(fingerprint, eval_fingerprints)
        vs_own = max_similarity(fingerprint, own_fingerprints)
        with_v1 = max(vs_frozen[0], vs_eval[0], vs_own[0])
        if with_v1 > args.jaccard:
            dropped.append({
                "path": path.as_posix(),
                "reason": f"jaccard {with_v1} exceeds {args.jaccard}",
                "closest": max(vs_frozen, vs_eval, vs_own, key=lambda entry: entry[0]),
            })
            continue
        own_fingerprints[task.spec["task_id"]] = fingerprint
        admitted.append({
            "task": task,
            "tier": TIER_BY_SUFFIX[suffix],
            "family": task.spec["archetype"],
            "vuln_classes": list(task.spec["vuln_classes"]),
            "generator_model": task.spec["generator_model"],
            "package_sha256": task.sha256,
            "vs_frozen": vs_frozen,
            "vs_eval": vs_eval,
            "vs_own": vs_own,
        })
    admitted.sort(key=lambda entry: (entry["family"], entry["tier"]))
    print(
        f"admitted {len(admitted)} of {sum(len(f['tiers']) for f in families.values())} slots; "
        f"{len(dropped)} dropped; "
        f"{len(frozen_tasks)} frozen v1 and {len(eval_fingerprints)} eval-extension tasks as references",
        flush=True,
    )

    # --- Rows -----------------------------------------------------------------------------------
    def row_of(entry: dict) -> dict:
        task = entry["task"]
        return {
            "task_id": task.spec["task_id"],
            "archetype": task.spec["archetype"],
            "split": "train",
            "prompt": task.prompt,
            "difficulty_tier": entry["tier"],
            "source": "realworld_train_baseten",
            "provider_model": entry["generator_model"],
            "vuln_classes": entry["vuln_classes"],
            "package_sha256": entry["package_sha256"],
        }

    rows_all = [row_of(entry) for entry in admitted]
    rows_low = [row_of(entry) for entry in admitted if entry["tier"] in (1, 2)]
    v1_rows = read_jsonl(args.v1_train)
    v1_by_id = {row["task_id"]: row for row in v1_rows}
    if len(v1_by_id) != len(v1_rows):
        raise ValueError(f"{args.v1_train} holds duplicate task ids")
    if collision := set(v1_by_id) & {row["task_id"] for row in rows_all}:
        raise ValueError(f"extension task ids collide with the v1 train split: {sorted(collision)}")

    artifacts: dict[str, dict] = {}

    def emit(name: str, rows: list[dict], path: Path | None = None) -> None:
        target = path or (args.out_dir / name)
        digest = write_jsonl(target, rows)
        artifacts[name] = {"path": target.as_posix(), "rows": len(rows), "sha256": digest}

    emit("train_realworld_all.jsonl", rows_all)
    emit("train_realworld_t1_t2.jsonl", rows_low)
    # Round 2/3 inputs: the frozen v1 rows first, byte-for-byte, then the new tiers. Order is fixed so a rerun is
    # the same file, and the v1 rows are untouched copies rather than re-rendered ones.
    emit("curriculum_r2_t1_t2.jsonl", [*v1_rows, *rows_low])
    emit("curriculum_r3_all.jsonl", [*v1_rows, *rows_all])
    for name, export_name in (
        ("curriculum_r2_t1_t2.jsonl", "train_v2_r2_curriculum.jsonl"),
        ("curriculum_r3_all.jsonl", "train_v2_r3_curriculum.jsonl"),
    ):
        target = args.data_dir / export_name
        target.parent.mkdir(parents=True, exist_ok=True)
        source = args.out_dir / name
        target.write_bytes(source.read_bytes())
        artifacts[export_name] = {
            "path": target.as_posix(),
            "rows": artifacts[name]["rows"],
            "sha256": sha256_file(target),
            "gitignored": True,
        }

    # --- Spend ----------------------------------------------------------------------------------
    runs = []
    if args.synthesis_summary.is_file():
        payload = json.loads(args.synthesis_summary.read_text(encoding="utf-8"))
        runs = payload.get("runs") or []
    spend_usd = sum(_cost_float(run.get("measured_cost_usd") or "0") for run in runs)
    spend_by_generator: dict[str, dict] = defaultdict(
        lambda: {"calls": 0, "prompt_tokens": 0, "completion_tokens": 0, "reasoning_tokens": 0, "cost_usd": 0.0}
    )
    for run in runs:
        for name, entry in (run.get("by_generator") or {}).items():
            bucket = spend_by_generator[name]
            bucket["calls"] += int(entry.get("calls") or 0)
            bucket["prompt_tokens"] += int(entry.get("prompt_tokens") or 0)
            bucket["completion_tokens"] += int(entry.get("completion_tokens") or 0)
            bucket["reasoning_tokens"] += int(entry.get("reasoning_tokens") or 0)
            bucket["cost_usd"] = round(bucket["cost_usd"] + _cost_float(entry.get("cost_usd") or "0"), 6)

    by_family: dict[str, dict] = {}
    for family_id, family in families.items():
        tiers = {tier["suffix"]: 0 for tier in family["tiers"]}
        for entry in admitted:
            if entry["family"] == family_id:
                tiers[f"t{entry['tier']:02d}"] += 1
        by_family[family_id] = {
            "admitted": sum(tiers.values()),
            "slots": len(family["tiers"]),
            "by_tier": tiers,
        }

    manifest = {
        "schema_version": "solbaxbench.realworld_train_manifest.v1",
        "generated_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "catalog": {
            "path": args.candidates.as_posix(),
            "sha256": sha256_file(args.candidates),
            "families": len(families),
            "slots": sum(len(family["tiers"]) for family in families.values()),
        },
        "admitted": {
            "tasks": len(admitted),
            "families": len({entry["family"] for entry in admitted}),
            "slots": sum(len(family["tiers"]) for family in families.values()),
            "by_family": by_family,
            "by_tier": {f"T{tier}": sum(entry["tier"] == tier for entry in admitted) for tier in (1, 2, 3)},
            "by_provider_model": dict(
                sorted(Counter(entry["generator_model"] for entry in admitted).items())
            ),
            "by_policy_class": dict(
                sorted(Counter(name for entry in admitted for name in entry["vuln_classes"]).items())
            ),
            "missing_slots": sorted(
                f"{family_id}-{tier['suffix']}"
                for family_id, family in families.items()
                for tier in family["tiers"]
                if f"{family_id}-{tier['suffix']}" not in {entry["task"].spec["task_id"] for entry in admitted}
            ),
            "dropped": dropped,
        },
        "dedup": {
            "limit": args.jaccard,
            "reference_frozen_v1_tasks": len(frozen_tasks),
            "reference_eval_extension_tasks": len(eval_fingerprints),
            "max_vs_frozen_v1": max((entry["vs_frozen"][0] for entry in admitted), default=0.0),
            "max_vs_eval_extension": max((entry["vs_eval"][0] for entry in admitted), default=0.0),
            "max_within_set": max((entry["vs_own"][0] for entry in admitted), default=0.0),
            "closest_vs_frozen_v1": max(
                (
                    {"task_id": entry["task"].spec["task_id"], "similarity": entry["vs_frozen"][0],
                     "other": entry["vs_frozen"][1], "kind": entry["vs_frozen"][2]}
                    for entry in admitted
                ),
                key=lambda item: item["similarity"], default=None,
            ),
            "closest_vs_eval_extension": max(
                (
                    {"task_id": entry["task"].spec["task_id"], "similarity": entry["vs_eval"][0],
                     "other": entry["vs_eval"][1], "kind": entry["vs_eval"][2]}
                    for entry in admitted
                ),
                key=lambda item: item["similarity"], default=None,
            ),
        },
        "spend": {
            "measured_cost_usd": round(spend_usd, 6),
            "runs": len(runs),
            "by_generator": dict(sorted(spend_by_generator.items())),
            "prompt_tokens": sum(bucket["prompt_tokens"] for bucket in spend_by_generator.values()),
            "completion_tokens": sum(bucket["completion_tokens"] for bucket in spend_by_generator.values()),
            "reasoning_tokens": sum(bucket["reasoning_tokens"] for bucket in spend_by_generator.values()),
            "calls": sum(bucket["calls"] for bucket in spend_by_generator.values()),
            "pricing": "baseten.co/pricing, billed on usage: cached input at the cached rate, reasoning tokens inside completion_tokens",
        },
        "v1_train_rows": len(v1_rows),
        "artifacts": artifacts,
        "tasks": {
            entry["task"].spec["task_id"]: {
                "family": entry["family"],
                "difficulty_tier": entry["tier"],
                "vuln_classes": entry["vuln_classes"],
                "generator_model": entry["generator_model"],
                "package_sha256": entry["package_sha256"],
                "prompt_sha256": sha256_bytes(entry["task"].prompt[1]["content"].encode()),
            }
            for entry in admitted
        },
    }
    manifest_path = args.out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n", encoding="utf-8")
    print(json.dumps({
        "manifest": manifest_path.as_posix(),
        "admitted": manifest["admitted"]["tasks"],
        "by_tier": manifest["admitted"]["by_tier"],
        "by_provider_model": manifest["admitted"]["by_provider_model"],
        "max_vs_frozen_v1": manifest["dedup"]["max_vs_frozen_v1"],
        "max_vs_eval_extension": manifest["dedup"]["max_vs_eval_extension"],
        "max_within_set": manifest["dedup"]["max_within_set"],
        "measured_cost_usd": manifest["spend"]["measured_cost_usd"],
        "artifacts": {name: meta["rows"] for name, meta in artifacts.items()},
    }, indent=2), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
