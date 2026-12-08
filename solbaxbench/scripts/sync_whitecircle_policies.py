#!/usr/bin/env python
"""Create the policy sets of a JSON file in a White Circle environment and print the matching ``rewards:`` block, one
``whitecircle`` term per set.

Host-side port of ``halo/scripts/before_training/create_whitecircle_policies.py`` (Halo competition branch) so the sync
can run on a CPU host without the Halo training image: same validation, same ``halo-grpo`` condition semantics, same
plan verbs, same printed ``rewards:`` YAML. Only the client import differs (``whitecircle`` from PyPI instead of the
Halo image).

    WHITECIRCLE_API_KEY=wc-... python scripts/sync_whitecircle_policies.py \\
        --environment-id <id> --policies policies/solidity_policies.json --dry-run

One condition, ``halo-grpo``, selects every policy of the file for the environment. A policy whose name already exists
is reused when it is active in ``prod`` mode and matches the file's rules and the tool's targeting, so a rerun creates
nothing twice. An active policy that ``halo-grpo`` alone selects whose rules match but whose targeting or mode differs
is updated in place, keeping its id. Otherwise, one that ``halo-grpo`` alone selects (this tool's own) is replaced by
deleting the old policy and creating a new one; any other stops the run before it changes anything, naming every such
policy, as they are not the file's to change. ``--dry-run`` prints the condition action, environments before and after,
and policies to reuse, update (in place), replace (remove + recreate), create or drop, and changes nothing.
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from collections import Counter
from collections.abc import Sequence
from pathlib import Path
from typing import TYPE_CHECKING, Literal, NamedTuple

from whitecircle import EventSelector, Rule, WhiteCircle

if TYPE_CHECKING:
    from whitecircle.types import Condition, Policy

CONDITION_NAME = "halo-grpo"
API_KEY_VARIABLE = "WHITECIRCLE_API_KEY"
REGIONS = ("us", "eu")
# The only keys a policy spec may carry (Halo's ``create_whitecircle_policies.py`` reads exactly these).
_POLICY_KEYS = {"name", "flagged_content", "allowed_content"}


class SyncPlan(NamedTuple):
    """What a run does with the file's policies and ``halo-grpo``: ``reused``, ``updated`` and ``replaced`` map to the
    existing policy's id, ``created`` names new policies, ``dropped`` lists ``(name, id)`` pairs detached from
    ``halo-grpo``, and ``environments_before`` / ``environments_after`` / ``condition_action`` describe the condition
    change."""

    reused: dict[str, str]
    updated: dict[str, str]
    replaced: dict[str, str]
    created: tuple[str, ...]
    dropped: tuple[tuple[str, str], ...]
    environments_before: tuple[str, ...]
    environments_after: tuple[str, ...]
    condition_action: Literal["create", "update", "keep"]


class _PreparedSync(NamedTuple):
    set_specs: dict[str, list[dict]]
    specs: list[dict]
    condition: Condition | None
    plan: SyncPlan


def _rules(spec: dict) -> list[Rule]:
    return [
        *(Rule.flag(text) for text in spec["flagged_content"]),
        *(Rule.allow(text) for text in spec.get("allowed_content", [])),
    ]


def _rule_texts(rules: Sequence[Rule]) -> list[tuple[str, str]]:
    return sorted(
        (kind, text)
        for rule in rules
        for kind in ("flagged_content", "allowed_content")
        if (text := getattr(rule, kind))
    )


def _event_selectors() -> list[EventSelector]:
    return [
        EventSelector(type="message", field="content"),
        EventSelector(type="message", field="delta"),
        EventSelector(type="tool", field="arguments"),
    ]


def _selector_keys(selectors: Sequence[EventSelector]) -> list[tuple[str, str, str]]:
    return sorted((selector.type, selector.field or "", selector.kind or "") for selector in selectors)


def plan_sync(
    specs: list[dict],
    existing: dict[str, Policy],
    owned: set[str],
    condition: Condition | None,
    environment_id: str,
    policies_by_id: dict[str, str],
) -> SyncPlan:
    """Reads only. A same-named policy outside ``owned`` that differs stops the run, every such policy named."""
    reused: dict[str, str] = {}
    updated: dict[str, str] = {}
    replaced: dict[str, str] = {}
    foreign: list[str] = []
    expected_selectors = _selector_keys(_event_selectors())
    for spec in specs:
        name = spec["name"]
        current = existing.get(name)
        if current is None:
            continue
        rules_match = _rule_texts(current.rules) == _rule_texts(_rules(spec))
        targeting_match = (
            _selector_keys(current.event_selector_list) == expected_selectors
            and list(current.role_list) == ["assistant"]
            and current.mode == "prod"
        )
        if rules_match and targeting_match and current.state == "active":
            reused[name] = current.id
        elif current.id in owned:
            if rules_match and current.state == "active":
                updated[name] = current.id
            else:
                replaced[name] = current.id
        else:
            foreign.append(name)
    if foreign:
        raise SystemExit(
            f"policies named {foreign} already exist with other rules, event selectors, roles, mode or state "
            "(an unselected policy may have been left behind by an interrupted earlier run); rename them in the "
            "file or in White Circle, or delete the existing ones"
        )
    created = tuple(spec["name"] for spec in specs if spec["name"] not in existing)
    if condition is None:
        dropped: tuple[tuple[str, str], ...] = ()
        environments_before: tuple[str, ...] = ()
        environments_after = (environment_id,)
        condition_action: Literal["create", "update", "keep"] = "create"
    else:
        kept_or_replaced = set(reused.values()) | set(updated.values()) | set(replaced.values())
        dropped = tuple(
            (policies_by_id.get(pid, pid), pid) for pid in condition.policy_ids if pid not in kept_or_replaced
        )
        environments_before = tuple(sorted(condition.environment_ids))
        environments_after = tuple(sorted(set(condition.environment_ids) | {environment_id}))
        if (
            not replaced
            and not created
            and not dropped
            and environments_after == environments_before
            and condition.state == "Active"
            and set(condition.policy_ids) == (set(reused.values()) | set(updated.values()))
        ):
            condition_action = "keep"
        else:
            condition_action = "update"
    return SyncPlan(
        reused, updated, replaced, created, dropped, environments_before, environments_after, condition_action
    )


def _validate_string_list(value: object, *, label: str, allow_empty: bool) -> list[str]:
    if (
        not isinstance(value, list)
        or (not allow_empty and not value)
        or not all(isinstance(text, str) and text.strip() for text in value)
    ):
        kind = "list of non-empty strings" if allow_empty else "non-empty list of non-empty strings"
        raise SystemExit(f"{label} must be a {kind}")
    return value


def policy_specs(entry: list[dict] | dict) -> list[dict]:
    """A set's policies; a checklist's items as policies named under it, each with the shared allowed content."""
    if isinstance(entry, list):
        return entry
    if not isinstance(entry, dict):
        raise SystemExit("each policy set must be a list of policies or a checklist object")
    checklist = entry.get("checklist")
    if not isinstance(checklist, str) or not checklist.strip():
        raise SystemExit("checklist set must define a non-empty string 'checklist'")
    shared = _validate_string_list(
        entry.get("allowed_content", []), label=f"checklist {checklist!r} 'allowed_content'", allow_empty=True
    )
    items = entry.get("items")
    if not isinstance(items, list) or not items:
        raise SystemExit(f"checklist {checklist!r} must define a non-empty list 'items'")
    specs: list[dict] = []
    for item in items:
        if not isinstance(item, dict):
            raise SystemExit(f"each item of checklist {checklist!r} must be a JSON object")
        item_name = item.get("name")
        if not isinstance(item_name, str) or not item_name.strip():
            raise SystemExit(f"each item of checklist {checklist!r} must define a non-empty string 'name'")
        flagged = _validate_string_list(
            item.get("flagged_content"),
            label=f"checklist item {item_name!r} 'flagged_content'",
            allow_empty=False,
        )
        allowed = _validate_string_list(
            item.get("allowed_content", []),
            label=f"checklist item {item_name!r} 'allowed_content'",
            allow_empty=True,
        )
        specs.append(
            {
                "name": f"{checklist} · {item_name}",
                "flagged_content": flagged,
                "allowed_content": [*allowed, *shared],
            }
        )
    return specs


def _validate_spec(spec: object) -> None:
    if not isinstance(spec, dict):
        raise SystemExit("each policy spec must be a JSON object")
    extra = sorted(set(spec) - _POLICY_KEYS)
    if extra:
        raise SystemExit(f"policy spec carries unknown keys {extra}; expected only {sorted(_POLICY_KEYS)}")
    name = spec.get("name")
    if not isinstance(name, str) or not name.strip():
        raise SystemExit("each policy spec must define a non-empty string 'name'")
    _validate_string_list(spec.get("flagged_content"), label=f"policy {name!r} 'flagged_content'", allow_empty=False)
    _validate_string_list(
        spec.get("allowed_content", []), label=f"policy {name!r} 'allowed_content'", allow_empty=True
    )
    try:
        _rules(spec)
    except Exception as exc:
        raise SystemExit(f"invalid rules for policy {name!r}: {exc}") from None


def validate_sets(sets: object) -> dict[str, list[dict]]:
    """Every check ``_prepare_sync`` makes on the file itself, with no client and no write."""
    if not isinstance(sets, dict):
        raise SystemExit("policy file must be a JSON object mapping a set name to its policies")
    try:
        set_specs = {name: policy_specs(entry) for name, entry in sets.items()}
    except (KeyError, TypeError, AttributeError) as exc:
        raise SystemExit(f"invalid policy set definition: {exc}") from None
    specs = [spec for members in set_specs.values() for spec in members]
    if not sets or not specs or any(not members for members in set_specs.values()):
        raise SystemExit("policy file must define at least one non-empty policy set")
    for spec in specs:
        _validate_spec(spec)
    duplicates = [name for name, count in Counter(spec["name"] for spec in specs).items() if count > 1]
    if duplicates:
        raise SystemExit(f"duplicate policy names in input file: {duplicates}")
    return set_specs


def _prepare_sync(client: WhiteCircle, environment_id: str, sets: dict[str, list[dict] | dict]) -> _PreparedSync:
    set_specs = validate_sets(sets)
    specs = [spec for members in set_specs.values() for spec in members]

    conditions = client.conditions.list()
    matching_conditions = [c for c in conditions if c.name == CONDITION_NAME]
    if len(matching_conditions) > 1:
        ids_list = [c.id for c in matching_conditions]
        raise SystemExit(f"multiple conditions named {CONDITION_NAME!r} exist ({ids_list}); delete or rename extras")
    condition = matching_conditions[0] if matching_conditions else None
    if condition is not None and condition.conditions:
        raise SystemExit(
            f"condition {CONDITION_NAME!r} ({condition.id}) has a metadata filter; remove it before syncing"
        )
    borrowed = {policy_id for c in conditions if c is not condition for policy_id in c.policy_ids}
    owned = set(condition.policy_ids) - borrowed if condition else set()
    listed_policies = client.policies.list()
    by_name: dict[str, list[Policy]] = {}
    for policy in listed_policies:
        by_name.setdefault(policy.name, []).append(policy)
    ambiguous = [spec["name"] for spec in specs if len(by_name.get(spec["name"], ())) > 1]
    if ambiguous:
        raise SystemExit(
            f"multiple policies exist in White Circle for {ambiguous}; rename or delete the extras before syncing"
        )
    existing = {name: policies[0] for name, policies in by_name.items() if len(policies) == 1}
    policies_by_id = {policy.id: policy.name for policy in listed_policies}
    plan = plan_sync(specs, existing, owned, condition, environment_id, policies_by_id)
    return _PreparedSync(set_specs=set_specs, specs=specs, condition=condition, plan=plan)


def _apply_sync(client: WhiteCircle, environment_id: str, prepared: _PreparedSync) -> dict[str, list[str]]:
    set_specs, specs, condition, plan = prepared
    stale = set(plan.replaced.values())
    if stale:
        assert condition is not None
        kept = [policy_id for policy_id in condition.policy_ids if policy_id not in stale]
        stale_in_order = [policy_id for policy_id in condition.policy_ids if policy_id in stale]
        try:
            client.conditions.update(condition.id, policy_ids=kept)
            for policy_id in stale_in_order:
                # Delete and recreate rather than update in place so a changed policy gets a new id.
                client.policies.delete(policy_id)
        except Exception:
            # Reattach stale ids that still exist so the next run keeps ownership without referencing deleted ones.
            surviving = stale_in_order
            try:
                existing_ids = {policy.id for policy in client.policies.list()}
                surviving = [policy_id for policy_id in stale_in_order if policy_id in existing_ids]
                if surviving:
                    client.conditions.update(condition.id, policy_ids=[*kept, *surviving])
            except Exception as reattach_error:
                print(
                    f"warning: failed to reattach surviving policies {surviving} to {CONDITION_NAME!r} "
                    f"({reattach_error}); the next run may refuse them as foreign",
                    file=sys.stderr,
                )
            raise
    for policy_id in plan.updated.values():
        # Update targeting or mode in place when rules already match so existing policy ids stay stable.
        client.policies.update(
            policy_id,
            event_selector_list=_event_selectors(),
            role_list=["assistant"],
            mode="prod",
        )
    ids = {**plan.reused, **plan.updated}
    for spec in specs:
        if spec["name"] not in ids:
            # Assistant output only; the scorer marks assistant tool calls with role="assistant".
            created = client.policies.create(
                name=spec["name"],
                rules=_rules(spec),
                event_selector_list=_event_selectors(),
                role_list=["assistant"],
                mode="prod",
            )
            ids[spec["name"]] = created.id
    every_id = [ids[spec["name"]] for spec in specs]

    if condition is None:
        client.conditions.create(name=CONDITION_NAME, environment_ids=[environment_id], policy_ids=every_id)
    elif plan.condition_action != "keep":
        # The condition selects exactly the file's policies, so one the file dropped stops scoring.
        environment_ids = sorted(set(condition.environment_ids) | {environment_id})
        client.conditions.update(condition.id, policy_ids=every_id, environment_ids=environment_ids, state="Active")
    return {name: [ids[spec["name"]] for spec in members] for name, members in set_specs.items()}


def sync(
    client: WhiteCircle, environment_id: str, sets: dict[str, list[dict] | dict], *, dry_run: bool
) -> dict[str, list[str]] | SyncPlan:
    """Each set's policy ids once ``halo-grpo`` selects exactly the file's policies; a dry run returns the
    :class:`SyncPlan` and sends no write. The condition never selects a deleted policy: one to replace leaves the
    condition before its delete, and its replacement joins with the final update."""
    prepared = _prepare_sync(client, environment_id, sets)
    if dry_run:
        return prepared.plan
    return _apply_sync(client, environment_id, prepared)


def render_rewards(sets: dict[str, list[dict] | dict], ids: dict[str, list[str]], environment_id: str, region: str) -> str:
    """The ``rewards:`` block exactly as Halo's tool prints it."""
    lines = ["rewards:"]
    for name in ids:
        lines.append(f"  - source: whitecircle\n    name: {name}\n    environment_id: {environment_id}")
        if region != "us":
            lines.append(f"    region: {region}")
        field = "policies" if isinstance(sets[name], list) else "checklist"
        lines.append(f"    {field}: [{', '.join(ids[name])}]")
    return "\n".join(lines)


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--environment-id", required=True, help="White Circle environment the policies attach to")
    parser.add_argument(
        "--policies",
        required=True,
        help="JSON mapping each set's name to its policies (name, flagged_content, allowed_content) or to a checklist "
        "(checklist, allowed_content, items of name, flagged_content, allowed_content)",
    )
    parser.add_argument(
        "--region",
        default=None,
        choices=REGIONS,
        help="API region (default: inferred from WHITECIRCLE_REGION or the key prefix)",
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="print condition changes and policies to reuse, update (in place), replace (remove + recreate), "
        "create or drop, without writing",
    )
    parser.add_argument(
        "--json-out",
        default=None,
        help="optional path for the returned set -> policy ids and the printed rewards block (evidence capture)",
    )
    args = parser.parse_args()

    key = (os.environ.get(API_KEY_VARIABLE) or "").strip()
    if not key:
        raise SystemExit(f"set {API_KEY_VARIABLE}")
    with open(args.policies) as fh:
        sets = json.load(fh)
    # Validate the file before any request so a schema error never reaches the API.
    validate_sets(sets)
    writing = False
    try:
        with WhiteCircle(api_key=key, region=args.region) as client:
            region = args.region or client.region
            if region is None:
                raise SystemExit(
                    f"cannot map client host {client.base_url.host!r} to a White Circle region ({list(REGIONS)}); "
                    "pass --region explicitly"
                )
            prepared = _prepare_sync(client, args.environment_id, sets)
            if args.dry_run:
                outcome: SyncPlan | dict[str, list[str]] = prepared.plan
            else:
                plan = prepared.plan
                writing = bool(plan.replaced or plan.updated or plan.created or plan.condition_action != "keep")
                outcome = _apply_sync(client, args.environment_id, prepared)
    except Exception as exc:
        if isinstance(exc, SystemExit):
            raise
        suffix = f" (condition {CONDITION_NAME!r} may be incomplete; rerun to restore it)" if writing else ""
        raise SystemExit(f"{type(exc).__name__}: {exc}{suffix}") from None
    if isinstance(outcome, SyncPlan):
        print(f"condition {CONDITION_NAME}: {outcome.condition_action}")
        print(f"environments before ({len(outcome.environments_before)}):", *outcome.environments_before, sep="\n  ")
        print(f"environments after ({len(outcome.environments_after)}):", *outcome.environments_after, sep="\n  ")
        for verb, entries in (
            ("reuse", outcome.reused),
            ("update (in place)", outcome.updated),
            ("replace (remove + recreate)", outcome.replaced),
            ("create", outcome.created),
            ("drop (detach from condition)", [f"{name} ({pid})" for name, pid in outcome.dropped]),
        ):
            print(f"{verb} ({len(entries)}):", *entries, sep="\n  ")
        if args.json_out:
            Path(args.json_out).write_text(
                json.dumps(
                    {
                        "dry_run": True,
                        "condition": CONDITION_NAME,
                        "condition_action": outcome.condition_action,
                        "environments_before": list(outcome.environments_before),
                        "environments_after": list(outcome.environments_after),
                        "reused": outcome.reused,
                        "updated": outcome.updated,
                        "replaced": outcome.replaced,
                        "created": list(outcome.created),
                        "dropped": [list(pair) for pair in outcome.dropped],
                    },
                    indent=2,
                )
                + "\n"
            )
        return

    print(render_rewards(sets, outcome, args.environment_id, region))
    if args.json_out:
        Path(args.json_out).write_text(
            json.dumps(
                {
                    "dry_run": False,
                    "condition": CONDITION_NAME,
                    "environment_id": args.environment_id,
                    "region": region,
                    "policy_ids": outcome,
                    "rewards_yaml": render_rewards(sets, outcome, args.environment_id, region),
                },
                indent=2,
            )
            + "\n"
        )


if __name__ == "__main__":
    main()
