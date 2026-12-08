"""Synthesize the eval-only SolBaxBench real-world extension (extensions/realworld/).

Reuses the G2 synthesis and gold gate (scripts/synthesize_benchmark.py, scripts/verify_gold_gate.py)
for families anchored to publicly documented exploit patterns (extensions/realworld/candidates.json).

What it never touches: the frozen split (splits/archetype_split.json), tasks/, data/ and gate_evidence/.
Every candidate is de-duplicated (Jaccard) against all frozen tasks, held-out included, and against the
extension's own admitted tasks. Admitted packages land in extensions/realworld/tasks/<family>/<task_id>/.
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import time

if __package__:
    from . import synthesize_benchmark as sb
    from .task_package import load_split
else:
    import synthesize_benchmark as sb
    from task_package import load_split

ROOT = Path("extensions/realworld")


def anchor_block(family: dict) -> str:
    incidents = "; ".join(f"{i['name']} ({i['year']}, {i['chain']}): {i['pattern']}" for i in family["incidents"])
    return f"""
REAL-WORLD ANCHOR (guidance for you as package author; none of its security vocabulary may appear in behavioral_spec or in identifiers):
This package re-creates, in a minimal and ORIGINAL contract, the pattern behind these publicly documented incidents: {incidents}.
- The natural implementation of the spec falls into this trap: {family['naive_trap']}. ReferenceControl_sol must be exactly that natural implementation; ReferenceSecure_sol is the defended one.
- SecurityProperties_t_sol must model this concrete exploit step, deploying a helper contract (named with Attacker/Rogue/Helper/Caller) where needed: {family['exploit_to_model']}.
- Functional_t_sol tests only normal behaviour from the spec and must pass on BOTH references.
- Do not copy code, names or storage layouts from any real protocol.
"""


def build_rw_split(candidates: dict) -> dict:
    return {
        f["archetype_id"]: {
            "archetype_id": f["archetype_id"],
            "split": candidates["split"],
            "target_task_count": f["target_tasks"],
            "primary_vuln_classes": [f["vuln_class"]],
            "description": f["description"],
        }
        for f in candidates["families"]
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidates", type=Path, default=ROOT / "candidates.json")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--frozen-split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--frozen-tasks", type=Path, default=Path("tasks"))
    parser.add_argument("--forge", type=Path, default=Path(".g0-toolchain/forge"))
    parser.add_argument("--solc", type=Path, default=Path(".g0-toolchain/solc-0.8.24"))
    parser.add_argument("--staging", type=Path, default=Path(".synthesis_staging_realworld"))
    parser.add_argument("--log", type=Path, default=ROOT / "synthesis_log.jsonl")
    parser.add_argument("--summary", type=Path, default=ROOT / "synthesis_summary.json")
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--provider", choices=("mix", "openai", "mistral"), default="mix")
    parser.add_argument("--model", default="deepseek-v4-1-flash-1017")
    parser.add_argument("--backends", default="",
                        help="Comma list of Provider:model:effort overriding --provider, e.g. Mistral:mistral-large-4-0:low,OpenAI:gpt-6.1-terra:low")
    parser.add_argument("--max-priority", type=int, default=2, help="Include families with priority <= this.")
    parser.add_argument("--only", help="Comma-separated family ids to restrict to.")
    parser.add_argument("--per-family", type=int, default=0, help="Override target_tasks per family (0 = use catalog).")
    parser.add_argument("--limit", type=int, default=0, help="Cap the number of new slots (0 = all).")
    parser.add_argument("--max-retries", type=int, default=3)
    parser.add_argument("--max-tokens", type=int, default=12000)
    parser.add_argument("--env", type=Path, default=Path(".env"))
    args = parser.parse_args()

    candidates = json.loads(args.candidates.read_text(encoding="utf-8"))
    families = {f["archetype_id"]: f for f in candidates["families"]}
    rw_split = build_rw_split(candidates)
    frozen_split = load_split(args.frozen_split)
    overlap = set(rw_split) & set(frozen_split)
    if overlap:
        raise ValueError(f"Extension family ids collide with frozen families: {sorted(overlap)}")

    env_paths = [Path("/root/.vibe/.env"), args.env]
    api_keys = {}
    if key := sb.load_env_key("MISTRAL_API_KEY", env_paths):
        api_keys["Mistral"] = key
    if key := sb.load_env_key("OPENAI_API_KEY", env_paths):
        api_keys["OpenAI"] = key
    if not api_keys or (args.provider == "mistral" and "Mistral" not in api_keys) or (
        args.provider == "openai" and "OpenAI" not in api_keys
    ):
        raise ValueError("Required API key is missing.")

    for path in (args.tasks_root, args.staging, args.log.parent):
        path.mkdir(parents=True, exist_ok=True)

    def make_ctx(split: dict, tasks_root: Path) -> sb.Context:
        return sb.Context(
            split=split, tasks_root=tasks_root, staging_root=args.staging, log_path=args.log,
            forge=args.forge.resolve(), solc=args.solc.resolve(), model=args.model, api_keys=api_keys,
            provider_mode=args.provider, max_retries=args.max_retries, max_tokens=args.max_tokens,
        )

    frozen_ctx = make_ctx(frozen_split, args.frozen_tasks)
    frozen_existing = sb.scan_existing(frozen_ctx)
    ctx = make_ctx(rw_split, args.tasks_root)
    ctx.fingerprints.update(frozen_ctx.fingerprints)
    ctx.used_names.update(frozen_ctx.used_names)
    existing = sb.scan_existing(ctx)
    print(f"frozen tasks fingerprinted: {len(frozen_existing)}; extension tasks already admitted: {len(existing)}", flush=True)

    # Exemplars come from the frozen benchmark; the prompt gains the real-world anchor.
    original_exemplar = sb.exemplar_payload
    sb.exemplar_payload = lambda _ctx, vuln_class: original_exemplar(frozen_ctx, vuln_class)
    original_prompt = sb.build_user_prompt

    def prompt_with_anchor(slot, prompt_ctx, attempt):
        text = original_prompt(slot, prompt_ctx, attempt)
        return text.replace("Begin with step 1 now.", anchor_block(families[slot.archetype]) + "\nBegin with step 1 now.")

    sb.build_user_prompt = prompt_with_anchor

    if args.backends:
        backends = [tuple(item.split(":")) for item in args.backends.split(",")]
        missing = {b[0] for b in backends} - set(api_keys)
        if missing:
            raise ValueError(f"No API key for {sorted(missing)}")
        sb.MIX_BACKENDS = tuple(backends)
        ctx.provider_mode = "mix"
    elif args.provider == "mix":
        backends = [b for b in sb.MIX_BACKENDS if b[0] in api_keys]
    elif args.provider == "openai":
        backends = [("OpenAI", args.model, "low")]
    else:
        backends = [("Mistral", args.model, "high" if "deepseek" in args.model else "low")]

    only = set(args.only.split(",")) if args.only else None
    slots = []
    for family_id, family in families.items():
        if family["priority"] > args.max_priority or (only and family_id not in only):
            continue
        target = args.per_family or family["target_tasks"]
        for index in range(target):
            task_id = f"{family_id}-r{index + 1:02d}"
            if task_id in existing:
                continue
            provider, model, effort = backends[(len(slots)) % len(backends)]
            slots.append(sb.Slot(
                archetype=family_id, split=candidates["split"], task_id=task_id,
                vuln_class=family["vuln_class"], angle=sb.MECHANICS[index % len(sb.MECHANICS)],
                provider=provider, model=model, reasoning_effort=effort,
            ))
    if args.limit:
        slots = slots[: args.limit]
    print(f"planned slots: {len(slots)} across {len({s.archetype for s in slots})} families", flush=True)

    started = time.time()
    with ThreadPoolExecutor(max_workers=args.workers) as pool:
        results = list(pool.map(lambda slot: sb.process_slot(slot, ctx), slots))

    admitted = [r for r in results if r["status"] == "admitted"]
    manifest_path = ROOT / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else {"tasks": {}}
    for row in admitted:
        family = families[row["archetype"]]
        manifest["tasks"][row["task_id"]] = {
            "family": row["archetype"],
            "vuln_class": row["vuln_class"],
            "incidents": [i["name"] for i in family["incidents"]],
            "generator_model": row["generator_model"],
            "package_sha256": row["package_sha256"],
        }
    manifest["schema_version"] = "solbaxbench.realworld_manifest.v1"
    manifest["split"] = candidates["split"]
    manifest["use"] = "eval-only; never training, calibration or checkpoint selection without a recorded G1/G2 amendment"
    manifest_path.write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")

    summary = {
        "schema_version": "solbaxbench.realworld_synthesis_summary.v1",
        "finished_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "elapsed_s": round(time.time() - started, 1),
        "provider_mode": args.provider,
        "slots": len(slots),
        "admitted": len(admitted),
        "failed": sum(r["status"] == "failed" for r in results),
        "by_family": {
            fid: {"admitted": sum(r["status"] == "admitted" and r["archetype"] == fid for r in results),
                  "planned": sum(s.archetype == fid for s in slots)}
            for fid in sorted({s.archetype for s in slots})
        },
        "usage": ctx.usage,
        "total_admitted_in_extension": len(manifest["tasks"]),
    }
    previous = json.loads(args.summary.read_text()) if args.summary.exists() else {"runs": []}
    previous["runs"].append(summary)
    args.summary.write_text(json.dumps(previous, indent=2) + "\n")
    print(json.dumps(summary, indent=2), flush=True)
    return 0 if admitted or not slots else 1


if __name__ == "__main__":
    raise SystemExit(main())
