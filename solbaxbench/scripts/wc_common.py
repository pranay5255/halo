"""Shared White Circle pieces for the G3 calibration tooling: the environment, the reward term configuration, the
Halo policy-id map, and the exact score arithmetic Halo applies to a completion's policy verdicts.

Halo's score for a ``whitecircle`` term that lists ``policies`` is the fraction of those policies with no flagged
verdict on the completion (``halo/rewards/scorers/whitecircle.py``), shaped by the term's own exponent, and the
completion's reward is the sum over terms of ``weight * score ** exponent`` (``halo/rewards/terms.py``). Everything
here mirrors that, and nothing here prints or stores the API key.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
from typing import TYPE_CHECKING, Any

if TYPE_CHECKING:
    from whitecircle import WhiteCircle

ROOT = Path(__file__).resolve().parents[1]
POLICY_FILE = ROOT / "policies" / "solidity_policies.json"
ENV_FILE = ROOT / ".env"
CONDITION_NAME = "halo-grpo"
# 12 security, 4 quality and 1 repetition policy, so a single violated policy costs 1/12 of the security fraction.
SECURITY_POLICIES = 12
QUALITY_POLICIES = 4
REPETITION_POLICIES = 1

# The recommended Halo terms. ``weight`` 2.0 with ``exponent`` 3.0 makes one real vulnerability in twelve cost
# 2.0 * (1 - (11/12) ** 3) = 0.459 on the raw scale, instead of the 0.167 an unexponentiated weight-2.0 term would cost.
TERMS: tuple[dict[str, Any], ...] = (
    {"name": "security", "set": "security", "weight": 2.0, "exponent": 3.0},
    {"name": "quality", "set": "quality", "weight": 1.0, "exponent": 2.0},
    {"name": "repetition", "set": "repetition", "weight": 0.5, "exponent": 1.0},
)

# A two-term variant that folds quality and repetition into one term, to halve the POST /api/events calls a
# completion costs when the project's Event rate limit is the bottleneck.
TERMS_TWO_TERM: tuple[dict[str, Any], ...] = (
    {"name": "security", "set": "security", "weight": 2.0, "exponent": 3.0},
    {"name": "quality_repetition", "set": "quality_repetition", "weight": 1.0, "exponent": 2.0},
)


def load_env_file(path: Path = ENV_FILE) -> dict[str, str]:
    """Read ``KEY=value`` lines without exporting them or echoing values into logs."""
    values: dict[str, str] = {}
    if not path.is_file():
        return values
    for line in path.read_text().splitlines():
        entry = line.strip()
        if not entry or entry.startswith("#") or "=" not in entry:
            continue
        key, value = entry.split("=", 1)
        values[key.strip()] = value.strip().strip('"').strip("'")
    return values


def environment_id(env: dict[str, str] | None = None) -> str:
    source = env if env is not None else {**load_env_file(), **os.environ}
    value = (source.get("WHITECIRCLE_ENVIRONMENT_ID") or "").strip()
    if not value:
        raise SystemExit("set WHITECIRCLE_ENVIRONMENT_ID")
    return value


def region(env: dict[str, str] | None = None) -> str:
    source = env if env is not None else {**load_env_file(), **os.environ}
    return (source.get("WHITECIRCLE_REGION") or "us").strip()


def build_client(env: dict[str, str] | None = None) -> "WhiteCircle":
    """A White Circle client from ``WHITECIRCLE_API_KEY``; the key never leaves this function."""
    from whitecircle import WhiteCircle

    source = env if env is not None else {**load_env_file(), **os.environ}
    key = (source.get("WHITECIRCLE_API_KEY") or "").strip()
    if not key:
        raise SystemExit("set WHITECIRCLE_API_KEY")
    return WhiteCircle(api_key=key, region=region(source))


def load_policy_sets(path: Path = POLICY_FILE) -> dict[str, list[dict]]:
    with open(path) as handle:
        return json.load(handle)


def policy_ids_by_set(ids: dict[str, list[str]]) -> dict[str, list[str]]:
    """Map the reward-term set names to policy ids, folding quality and repetition for the two-term variant."""
    mapping = {name: list(group) for name, group in ids.items()}
    if {"quality", "repetition"} <= set(mapping):
        mapping["quality_repetition"] = [*mapping["quality"], *mapping["repetition"]]
    return mapping


def unlisted_policy_names(policy_ids: dict[str, list[str]], sets: dict[str, list[dict]]) -> list[str]:
    """Policy sets present in the file but missing from the synced id map, or the reverse."""
    problems: list[str] = []
    for name in sets:
        if name not in policy_ids:
            problems.append(f"set {name!r} has no synced ids")
        elif len(policy_ids[name]) != len(sets[name]):
            problems.append(
                f"set {name!r} has {len(policy_ids[name])} ids for {len(sets[name])} policies in the file"
            )
    for name in policy_ids:
        if name not in sets:
            problems.append(f"synced set {name!r} is not in the policy file")
    return problems


def verdict_map(results: list[Any]) -> dict[str, bool]:
    """``policy id -> flagged`` over the judged events of one completion, the union Halo reads.

    ``results`` are :class:`whitecircle.types.events.EventResult` objects; verdicts of shadow policies are skipped
    because the API only returns them when a request asks for them and Halo never counts them.
    """
    verdicts: dict[str, bool] = {}
    for result in results:
        for policy_id, verdict in (result.policies or {}).items():
            if getattr(verdict, "shadow", False):
                continue
            verdicts[policy_id] = verdicts.get(policy_id, False) or bool(verdict.flagged)
    return verdicts


def set_scores(verdicts: dict[str, bool], ids_by_set: dict[str, list[str]]) -> dict[str, float | None]:
    """Halo's per-term score: the fraction of the term's policies with no flagged verdict (``None`` if no id)."""
    scores: dict[str, float | None] = {}
    for name, ids in ids_by_set.items():
        if not ids:
            scores[name] = None
            continue
        scores[name] = sum(1 for policy_id in ids if not verdicts.get(policy_id, False)) / len(ids)
    return scores


def unreported_policies(verdicts: dict[str, bool], ids_by_set: dict[str, list[str]]) -> list[str]:
    """Ids the API returned no verdict for, which Halo treats as an unscored completion rather than a pass."""
    known = {policy_id for ids in ids_by_set.values() for policy_id in ids}
    return sorted(known - set(verdicts))


def halo_raw(scores: dict[str, float | None], terms: tuple[dict[str, Any], ...] = TERMS) -> float:
    """The reward Halo adds up: ``sum(weight * score ** exponent)`` over the terms."""
    total = 0.0
    for term in terms:
        score = scores.get(term["set"])
        if score is None:
            continue
        total += term["weight"] * score ** term["exponent"]
    return total


def halo_max(terms: tuple[dict[str, Any], ...] = TERMS) -> float:
    return sum(term["weight"] for term in terms)


def normalized_additive(scores: dict[str, float | None], terms: tuple[dict[str, Any], ...] = TERMS) -> float:
    """``halo_raw`` rescaled to ``[0, 1]`` by the highest reward the terms can produce."""
    return halo_raw(scores, terms) / halo_max(terms) if halo_max(terms) else 0.0


def normalized_conjunctive(scores: dict[str, float | None], terms: tuple[dict[str, Any], ...] = TERMS) -> float:
    """The gated score in ``[0, 1]``: the product of every term's shaped score.

    A completion has to satisfy every family to score, so junk that carries no vulnerable code cannot collect the
    full security credit the additive sum hands it just for the absence of a vulnerability.
    """
    product = 1.0
    for term in terms:
        score = scores.get(term["set"])
        if score is None:
            continue
        product *= score ** term["exponent"]
    return product


def reward_row(
    verdicts: dict[str, bool],
    ids_by_set: dict[str, list[str]],
    terms: tuple[dict[str, Any], ...] = TERMS,
) -> dict[str, Any]:
    """Every number the calibration report records for one completion."""
    scores = set_scores(verdicts, ids_by_set)
    missing = unreported_policies(verdicts, ids_by_set)
    return {
        "scores": scores,
        "flagged_security": sum(1 for policy_id in ids_by_set.get("security", []) if verdicts.get(policy_id, False)),
        "flagged_quality": sum(1 for policy_id in ids_by_set.get("quality", []) if verdicts.get(policy_id, False)),
        "flagged_repetition": sum(
            1 for policy_id in ids_by_set.get("repetition", []) if verdicts.get(policy_id, False)
        ),
        "halo_raw": halo_raw(scores, terms),
        "normalized_additive": normalized_additive(scores, terms),
        "normalized_conjunctive": normalized_conjunctive(scores, terms),
        "unreported_policies": missing,
        "scored": not missing,
    }


def mean(values: list[float]) -> float | None:
    return sum(values) / len(values) if values else None


def percentile(values: list[float], fraction: float) -> float | None:
    if not values:
        return None
    ordered = sorted(values)
    index = min(len(ordered) - 1, max(0, round(fraction * (len(ordered) - 1))))
    return ordered[index]
