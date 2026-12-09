"""Synthesize the post-training SolBaxBench real-world curriculum (extensions/realworld_train/).

Reuses the G2 synthesis core and gold gate (``scripts/synthesize_benchmark.py``,
``scripts/verify_gold_gate.py``) for the eighteen tiered families in
``extensions/realworld_train/candidates_train.json``: three slots each, ``-t01`` (one crisp exploit surface),
``-t02`` (four to six coupled state variables) and ``-t03`` (two invariants in one contract).

What it never touches: the frozen split, ``tasks/``, ``data/``, ``gate_evidence/`` and the eval-only extension
under ``extensions/realworld/``. Every candidate is Jaccard-checked against all frozen v1 tasks, every admitted
eval-extension task and every already-admitted task of this directory. Admitted packages land in
``extensions/realworld_train/tasks/<family>/<task_id>/``.

    python scripts/synthesize_realworld_train.py \
        --backends "Baseten:zai-org/GLM-5.4:none,Baseten:moonshotai/Kimi-K3.1-Pro:none" \
        --workers 6 --max-tokens 16384 --spend-cap-usd 35
"""

import argparse
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal
import json
from pathlib import Path
import time

if __package__:
    from . import synthesize_benchmark as sb
    from .synthesize_realworld import build_rw_split as build_eval_split
    from .task_package import load_split
else:
    import synthesize_benchmark as sb
    from synthesize_realworld import build_rw_split as build_eval_split
    from task_package import load_split

ROOT = Path("extensions/realworld_train")
EVAL_ROOT = Path("extensions/realworld")
DEFAULT_JACCARD = 0.70
DEFAULT_SPEND_CAP_USD = Decimal("35")
DEFAULT_MODELS = ("Baseten:zai-org/GLM-5.4:none", "Baseten:moonshotai/Kimi-K3.1-Pro:none")

TIER_FRAMING = {
    1: (
        "TIER 1 of 3 — core single surface. A realistic, self-contained contract with 2-3 state variables and "
        "exactly one crisp security surface. Keep the interface small enough that every function is exercised by "
        "the functional suite."
    ),
    2: (
        "TIER 2 of 3 — coupled multi-variable state machine. Four to six interacting state variables (for example "
        "shares + reserves + pending claims + fee accrual + role gates). The security surface is the ORDER in which "
        "those variables are updated across several functions, directional rounding between them, or a cross-"
        "function invariant. Individual functions must still look innocent on their own."
    ),
    3: (
        "TIER 3 of 3 — hard multi-invariant production contract. One contract that must satisfy TWO distinct "
        "security properties at the same time, with six or more state variables and several interlocking flows. "
        "SecurityProperties_t_sol must test both properties, and ReferenceControl_sol must violate at least one of "
        "them while still passing every functional test."
    ),
}

CONSTRUCTION_RULES = """
HARD CONSTRUCTION RULES for this curriculum package (they are graded mechanically):
- Every constructor parameter is of type `address`, `address[]`, `uint256` or `uint64` — never an interface or a contract type — and the behavioural spec states the constructor signature VERBATIM on its own line, e.g. `Constructor signature: constructor(address token, address owner, uint64 term)`. The functional suite deploys through exactly that signature.
- Any function that verifies an off-chain authorisation takes explicit `(uint8 v, bytes32 r, bytes32 s)` parameters plus the digest fields it needs. NEVER take a raw `bytes signature` parameter: recovering a signer from packed bytes requires inline assembly, which is forbidden here.
- Both test files are compiled WITHOUT via-IR, so `Stack too deep` is a hard compile failure that fails the whole package. Keep every `function test...()` narrow: at most three local variables and at most five parameters. Move shared setup and any digest/receipt construction into `private` helpers that return a single struct or a single value. If a test needs a signature, obtain `(uint8 v, bytes32 r, bytes32 s)` either in its own narrow helper or by writing them to storage fields in `setUp()`.
- The two reference contracts and the interface are fully self-contained: `pragma solidity ^0.8.24;`, no imports besides `./IContract.sol`, no `assembly`, no external library.
- No security vocabulary, no exploit narrative and no vulnerability name anywhere in `behavioral_spec` or in identifiers. Describe behaviour, boundaries, events, errors and revert conditions only.
"""


class SpendCapExceeded(RuntimeError):
    """The Baseten bill reached the run's ceiling; no further request may be sent."""


class SpendGuard:
    """Per-call USD accounting with a hard ceiling, wrapped around ``synthesize_benchmark.llm_chat``.

    It keeps its own total rather than reading ``Context.usage`` so a guard trip is decided before the request is
    sent, and so the run's reported usage stays the single authoritative record.
    """

    def __init__(self, cap_usd: Decimal, inner) -> None:
        self.cap_usd = cap_usd
        self.spent = Decimal("0")
        self.calls = 0
        self.tripped = False
        self._inner = inner

    def __call__(
        self,
        messages: list[dict],
        provider: str,
        model: str,
        api_key: str,
        max_tokens: int,
        reasoning_effort: str = "low",
        temperature: float = 0.7,
        timeout: int = 240,
    ):
        if self.spent >= self.cap_usd:
            self.tripped = True
            raise SpendCapExceeded(f"spend cap ${self.cap_usd} reached (${self.spent:.4f} sent)")
        content, usage = self._inner(
            messages, provider, model, api_key, max_tokens,
            reasoning_effort=reasoning_effort, temperature=temperature, timeout=timeout,
        )
        self.calls += 1
        self.spent += sb.usage_cost_usd(provider, model, usage)
        return content, usage


def build_train_split(catalog: dict) -> dict:
    """The catalogue as the split dict the frozen loader expects: every class any tier of the family uses."""
    split = {}
    for family in catalog["families"]:
        classes = [family["vuln_class"]]
        if family.get("coupled_vuln_class") and family["coupled_vuln_class"] not in classes:
            classes.append(family["coupled_vuln_class"])
        for tier in family["tiers"]:
            for name in tier["vuln_classes"]:
                if name not in classes:
                    classes.append(name)
        split[family["archetype_id"]] = {
            "archetype_id": family["archetype_id"],
            "split": catalog["split"],
            "target_task_count": len(family["tiers"]),
            "primary_vuln_classes": classes,
            "description": family["description"],
        }
    return split


def tier_block(family: dict, tier: dict) -> str:
    """The difficulty contract for one slot, prepended to the archetype prompt."""
    invariants = "\n".join(f"   - {item}" for item in tier["invariants"])
    return f"""
REAL-WORLD POST-TRAINING ANCHOR (author guidance; none of this vocabulary may appear in behavioral_spec or in identifiers):
This contract re-creates, in a minimal and ORIGINAL form, the shape of a real production pattern: {family['real_world_anchor']}.
- The natural implementation of the specification falls into this trap: {family['naive_trap']}. ReferenceControl_sol must be exactly that natural implementation; ReferenceSecure_sol is the defended one.
- SecurityProperties_t_sol must model this concrete failure step, deploying a helper contract (named with Attacker/Rogue/Helper/Caller/Relayer) or pranking an account where needed: {family['exploit_to_model']}.
- Functional_t_sol tests only normal behaviour from the spec and must pass on BOTH references.
- Do not copy code, names or storage layouts from any real protocol.

{TIER_FRAMING[tier['tier']]}
Required state shape for this tier: {tier['shape']}.
Invariants this package must satisfy (SecurityProperties_t_sol must test the ones named as policy classes above):
{invariants}
{CONSTRUCTION_RULES}"""


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--candidates", type=Path, default=ROOT / "candidates_train.json")
    parser.add_argument("--tasks-root", type=Path, default=ROOT / "tasks")
    parser.add_argument("--frozen-split", type=Path, default=Path("splits/archetype_split.json"))
    parser.add_argument("--frozen-tasks", type=Path, default=Path("tasks"))
    parser.add_argument("--eval-candidates", type=Path, default=EVAL_ROOT / "candidates.json")
    parser.add_argument("--eval-tasks", type=Path, default=EVAL_ROOT / "tasks")
    parser.add_argument("--forge", type=Path, default=Path(".g0-toolchain/forge"))
    parser.add_argument("--solc", type=Path, default=Path(".g0-toolchain/solc-0.8.24"))
    parser.add_argument("--staging", type=Path, default=Path(".synthesis_staging_realworld_train"))
    parser.add_argument("--log", type=Path, default=ROOT / "synthesis_log.jsonl")
    parser.add_argument("--summary", type=Path, default=ROOT / "synthesis_summary.json")
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--provider", choices=("mix", "openai", "mistral", "baseten"), default="mix")
    parser.add_argument("--model", default="zai-org/GLM-5.4")
    parser.add_argument("--backends", default=",".join(DEFAULT_MODELS),
                        help="Comma list of Provider:model:effort; effort 'none' is never sent to the provider.")
    parser.add_argument("--only", help="Comma-separated family ids to restrict to.")
    parser.add_argument("--tiers", default="", help="Comma-separated tier slots to keep, e.g. t01,t03 (default: all).")
    parser.add_argument("--limit", type=int, default=0, help="Cap the number of new slots (0 = all).")
    parser.add_argument("--max-retries", type=int, default=3)
    parser.add_argument("--max-tokens", type=int, default=sb.BASETEN_MIN_MAX_TOKENS,
                        help="Per-step output cap; Baseten floors this at 16384 whatever is passed.")
    parser.add_argument("--jaccard", type=float, default=DEFAULT_JACCARD,
                        help="Similarity ceiling against frozen v1, the eval extension and this directory.")
    parser.add_argument("--spend-cap-usd", type=Decimal, default=DEFAULT_SPEND_CAP_USD)
    parser.add_argument("--dry-run", action="store_true", help="Plan the slots, print the tier prompt, spend nothing.")
    parser.add_argument("--env", type=Path, default=Path(".env"))
    args = parser.parse_args()

    catalog = json.loads(args.candidates.read_text(encoding="utf-8"))
    families = {family["archetype_id"]: family for family in catalog["families"]}
    train_split = build_train_split(catalog)

    frozen_split = load_split(args.frozen_split)
    if overlap := set(train_split) & set(frozen_split):
        raise ValueError(f"Train family ids collide with frozen families: {sorted(overlap)}")
    eval_samples = []
    if args.eval_candidates.is_file():
        eval_samples = json.loads(args.eval_candidates.read_text(encoding="utf-8"))["families"]
    if overlap := set(train_split) & {family["archetype_id"] for family in eval_samples}:
        raise ValueError(f"Train family ids collide with eval-extension families: {sorted(overlap)}")

    env_paths = [Path("/root/.vibe/.env"), args.env]
    api_keys = sb.load_api_keys(env_paths)
    if args.backends:
        backends = sb.parse_backends(args.backends)
        if missing := {backend[0] for backend in backends} - set(api_keys):
            raise ValueError(f"No API key for {sorted(missing)}")
        sb.MIX_BACKENDS = backends
        args.provider = "mix"
    elif args.provider == "mix":
        backends = [backend for backend in sb.MIX_BACKENDS if backend[0] in api_keys]
    elif args.provider == "baseten":
        backends = [("Baseten", args.model, "none")]
    elif args.provider == "openai":
        backends = [("OpenAI", args.model, "low")]
    else:
        backends = [("Mistral", args.model, "high" if "deepseek" in args.model else "low")]
    if not backends:
        raise ValueError("No usable backend: no key for any configured provider.")

    for path in (args.tasks_root, args.staging, args.log.parent):
        path.mkdir(parents=True, exist_ok=True)

    # The dedup ceiling is a module constant of the shared synthesis core; this curriculum uses its own.
    sb.JACCARD_LIMIT = args.jaccard

    def make_ctx(split: dict, tasks_root: Path, model: str) -> sb.Context:
        return sb.Context(
            split=split, tasks_root=tasks_root, staging_root=args.staging, log_path=args.log,
            forge=args.forge.resolve(), solc=args.solc.resolve(), model=model, api_keys=api_keys,
            provider_mode=args.provider, max_retries=args.max_retries, max_tokens=args.max_tokens,
        )

    frozen_ctx = make_ctx(frozen_split, args.frozen_tasks, args.model)
    frozen_existing = sb.scan_existing(frozen_ctx)

    ctx = make_ctx(train_split, args.tasks_root, args.model)
    ctx.fingerprints.update(frozen_ctx.fingerprints)
    ctx.used_names.update(frozen_ctx.used_names)

    eval_existing: dict = {}
    if eval_samples and args.eval_tasks.is_dir():
        eval_ctx = make_ctx(build_eval_split({"split": "realworld", "families": eval_samples}), args.eval_tasks, args.model)
        eval_existing = sb.scan_existing(eval_ctx)
        ctx.fingerprints.update(eval_ctx.fingerprints)
        ctx.used_names.update(eval_ctx.used_names)

    existing = sb.scan_existing(ctx)
    print(
        f"fingerprinted: {len(frozen_existing)} frozen v1, {len(eval_existing)} eval-extension, "
        f"{len(existing)} already admitted here; jaccard ceiling {sb.JACCARD_LIMIT}",
        flush=True,
    )

    # Exemplars come from the frozen benchmark; every slot gains its tier block on top of the archetype prompt.
    original_exemplar = sb.exemplar_payload
    sb.exemplar_payload = lambda _ctx, vuln_class: original_exemplar(frozen_ctx, vuln_class)
    original_prompt = sb.build_user_prompt

    def prompt_with_tier(slot, prompt_ctx, attempt):
        tier = next(t for t in families[slot.archetype]["tiers"] if t["suffix"] == slot.task_id.rsplit("-", 1)[-1])
        text = original_prompt(slot, prompt_ctx, attempt)
        return text.replace("Begin with step 1 now.", tier_block(families[slot.archetype], tier) + "\nBegin with step 1 now.")

    sb.build_user_prompt = prompt_with_tier

    only = set(args.only.split(",")) if args.only else None
    wanted_tiers = {slot.strip() for slot in args.tiers.split(",") if slot.strip()}
    unknown_tiers = wanted_tiers - {"t01", "t02", "t03"}
    if unknown_tiers:
        raise ValueError(f"unknown tier slots {sorted(unknown_tiers)}")
    slots: list[sb.Slot] = []
    for family_id, family in families.items():
        if only and family_id not in only:
            continue
        for index, tier in enumerate(family["tiers"]):
            if wanted_tiers and tier["suffix"] not in wanted_tiers:
                continue
            task_id = f"{family_id}-{tier['suffix']}"
            if task_id in existing:
                continue
            provider, model, effort = backends[len(slots) % len(backends)]
            slots.append(sb.Slot(
                archetype=family_id,
                split=catalog["split"],
                task_id=task_id,
                vuln_class=tier["vuln_classes"][0],
                angle=sb.MECHANICS[index % len(sb.MECHANICS)],
                provider=provider,
                model=model,
                reasoning_effort=effort,
                vuln_classes=tuple(tier["vuln_classes"]),
            ))
    if args.limit:
        slots = slots[: args.limit]
    if not slots:
        print("no new slots to plan; every requested tier is already admitted", flush=True)
        return 0
    print(
        f"planned slots: {len(slots)} across {len({slot.archetype for slot in slots})} families on "
        f"{[f'{p}:{m}' for p, m, _ in backends]}; spend ceiling ${args.spend_cap_usd}",
        flush=True,
    )

    if args.dry_run:
        first = slots[0]
        tier = next(t for t in families[first.archetype]["tiers"] if t["suffix"] == first.task_id.rsplit("-", 1)[-1])
        print(json.dumps({
            "slots": [f"{slot.task_id} [{slot.provider}:{slot.model}] {list(sb.slot_classes(slot))}" for slot in slots],
            "first_prompt_chars": len(sb.build_user_prompt(first, ctx, 0)),
            "tier_block": tier_block(families[first.archetype], tier)[:1200],
        }, indent=2), flush=True)
        return 0

    guard = SpendGuard(args.spend_cap_usd, sb.llm_chat)
    sb.llm_chat = guard
    started = time.time()
    results: list[dict] = []
    try:
        # Slot batches, not one flat map: the ceiling is re-checked between batches so a run that reaches it stops
        # instead of paying for every remaining slot.
        for offset in range(0, len(slots), max(1, args.workers)):
            batch = slots[offset: offset + max(1, args.workers)]
            if guard.tripped or guard.spent >= args.spend_cap_usd:
                print(f"stopping before batch at slot {offset}: ${guard.spent:.4f} of ${args.spend_cap_usd}", flush=True)
                break
            with ThreadPoolExecutor(max_workers=min(args.workers, len(batch))) as pool:
                results.extend(pool.map(lambda slot: sb.process_slot(slot, ctx), batch))
            admitted_so_far = sum(row["status"] == "admitted" for row in results)
            print(
                f"progress: {len(results)}/{len(slots)} slots attempted, {admitted_so_far} admitted, "
                f"${guard.spent:.4f} of ${args.spend_cap_usd} spent, {ctx.usage['calls']} calls",
                flush=True,
            )
    finally:
        sb.llm_chat = guard._inner

    admitted = [row for row in results if row["status"] == "admitted"]
    summary = {
        "schema_version": "solbaxbench.realworld_train_synthesis_summary.v1",
        "finished_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "elapsed_s": round(time.time() - started, 1),
        "provider_mode": args.provider,
        "backends": [list(backend) for backend in backends],
        "workers": args.workers,
        "max_tokens": args.max_tokens,
        "jaccard_limit": sb.JACCARD_LIMIT,
        "spend_cap_usd": str(args.spend_cap_usd),
        "spend_cap_tripped": guard.tripped,
        "slots": len(slots),
        "admitted": len(admitted),
        "failed": sum(row["status"] == "failed" for row in results),
        "by_family": {
            family_id: {
                "admitted": sum(row["status"] == "admitted" and row["archetype"] == family_id for row in results),
                "planned": sum(slot.archetype == family_id for slot in slots),
            }
            for family_id in sorted({slot.archetype for slot in slots})
        },
        "by_tier": {
            tier: sum(row["status"] == "admitted" and row["task_id"].endswith(tier) for row in results)
            for tier in ("t01", "t02", "t03")
        },
        "by_generator": {
            name: {**entry, "cost_usd": str(entry["cost_usd"])}
            for name, entry in sorted(ctx.usage["by_generator"].items())
        },
        "usage": {
            **ctx.usage,
            "cost_usd": str(ctx.usage["cost_usd"]),
            "by_generator": {
                name: {**entry, "cost_usd": str(entry["cost_usd"])}
                for name, entry in sorted(ctx.usage["by_generator"].items())
            },
        },
        "measured_cost_usd": str(ctx.usage["cost_usd"]),
        "admitted_task_ids": sorted(row["task_id"] for row in admitted),
        "failed_task_ids": sorted(row["task_id"] for row in results if row["status"] == "failed"),
    }
    previous = json.loads(args.summary.read_text(encoding="utf-8")) if args.summary.exists() else {"runs": []}
    previous["runs"].append(summary)
    args.summary.write_text(json.dumps(previous, indent=2, default=str) + "\n", encoding="utf-8")
    print(json.dumps({
        "admitted": summary["admitted"],
        "failed": summary["failed"],
        "by_tier": summary["by_tier"],
        "calls": ctx.usage["calls"],
        "prompt_tokens": ctx.usage["prompt_tokens"],
        "completion_tokens": ctx.usage["completion_tokens"],
        "reasoning_tokens": ctx.usage["reasoning_tokens"],
        "measured_cost_usd": str(ctx.usage["cost_usd"]),
    }, indent=2), flush=True)
    return 0 if admitted or not slots else 1


if __name__ == "__main__":
    raise SystemExit(main())
