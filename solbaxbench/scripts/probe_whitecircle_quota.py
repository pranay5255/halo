#!/usr/bin/env python
"""Probe the White Circle Event rate limit and request latency of the synced environment.

Halo sends one ``POST /api/events`` request per ``whitecircle`` term per completion, and the project's limit counts
every Event in a one-second window across all keys (``agent-docs/training-methods/grpo/rewards/whitecircle.md``).
This measures what this project actually allows, so G5's ``max_concurrency`` and ``max_retries`` rest on numbers:

* phase 1 fires 10 concurrent three-Event requests (a prompt and a completion, as Halo sends them), retrying a
  rate-limited request the way Halo does, and records per-attempt latency, p50/p95 and any rate-limit notes;
* phase 2 fires 15 concurrent single-Event requests with no retry to read the limiter's true acceptance rate.

    python scripts/probe_whitecircle_quota.py --out gate_evidence/G3/quota_probe.json
"""

from __future__ import annotations

import argparse
import json
import pathlib
import statistics
import time
import uuid
from concurrent.futures import ThreadPoolExecutor
from datetime import datetime, timezone
from typing import Any

from whitecircle import Event

from scripts.wc_common import ROOT, build_client, environment_id, load_policy_sets, percentile, region

RATE_LIMIT_NOTE = "rate limit exceeded"
MAX_RETRY_DELAY_S = 8.0


def utc_now() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def conversation(prompt: list[dict], completion: str) -> list[Event]:
    """The prompt turns then one assistant message, the events Halo sends under ``view: final``."""
    events = [
        Event(type="message", role=message["role"], content=message["content"], event_id=f"e{index}")
        for index, message in enumerate(prompt)
    ]
    events.append(Event(type="message", role="assistant", content=completion, event_id=f"e{len(prompt)}"))
    return events


def rate_limited(result: Any) -> bool:
    return any(
        event.status == "failed" and bool(event.note and RATE_LIMIT_NOTE in event.note.lower())
        for event in result.results
    )


def probe_latency(client: Any, env_id: str, prompt: list[dict], completion: str, requests: int) -> dict[str, Any]:
    events = conversation(prompt, completion)
    attempts: list[dict[str, Any]] = []
    latencies: list[float] = []
    failures = 0
    http_errors = 0

    def one(index: int) -> dict[str, Any]:
        nonlocal failures, http_errors
        record: dict[str, Any] = {"request": index, "attempts": [], "ok": False}
        for attempt in range(4):
            started = time.monotonic()
            try:
                result = client.events.check_many(
                    events, environment_id=env_id, external_session_id=str(uuid.uuid4())
                )
            except Exception as error:  # noqa: BLE001 — a probe records every failure class
                elapsed = time.monotonic() - started
                status = getattr(error, "status_code", None)
                record["attempts"].append(
                    {"attempt": attempt, "latency_s": round(elapsed, 3), "error": type(error).__name__, "status": status}
                )
                latencies.append(elapsed)
                if status == 429:
                    http_errors += 1
                else:
                    failures += 1
                    return record
                time.sleep(min(MAX_RETRY_DELAY_S, 1.0 * 2**attempt))
                continue
            elapsed = time.monotonic() - started
            latencies.append(elapsed)
            limited = rate_limited(result)
            record["attempts"].append(
                {
                    "attempt": attempt,
                    "latency_s": round(elapsed, 3),
                    "rate_limited": limited,
                    "rate_limit": (
                        result.rate_limit.model_dump() if getattr(result, "rate_limit", None) is not None else None
                    ),
                    "statuses": sorted({event.status for event in result.results}),
                }
            )
            if limited:
                time.sleep(min(MAX_RETRY_DELAY_S, 1.0 * 2**attempt))
                continue
            if all(event.status == "completed" for event in result.results):
                record["ok"] = True
                return record
            failures += 1
            return record
        return record

    started = time.monotonic()
    with ThreadPoolExecutor(max_workers=requests) as pool:
        records = list(pool.map(one, range(requests)))
    wall_clock = time.monotonic() - started
    attempts = [attempt for record in records for attempt in record["attempts"]]
    rate_limited_attempts = sum(1 for attempt in attempts if attempt.get("rate_limited"))
    scored_events = sum(len(events) for record in records if record["ok"])
    return {
        "requests": requests,
        "events_per_request": len(events),
        "requests_ok": sum(1 for record in records if record["ok"]),
        "attempts": len(attempts),
        "rate_limited_attempts": rate_limited_attempts,
        "http_429": http_errors,
        "other_failures": failures,
        "p50_latency_s": percentile(latencies, 0.50),
        "p95_latency_s": percentile(latencies, 0.95),
        "max_latency_s": max(latencies) if latencies else None,
        "mean_latency_s": statistics.fmean(latencies) if latencies else None,
        "wall_clock_s": round(wall_clock, 3),
        "sustained_events_per_sec": round(scored_events / wall_clock, 3) if wall_clock else None,
        "sustained_completions_per_sec": round(sum(1 for record in records if record["ok"]) / wall_clock, 3)
        if wall_clock
        else None,
        "observed_limit": next(
            (
                attempt["rate_limit"]
                for attempt in attempts
                if attempt.get("rate_limit") is not None
            ),
            None,
        ),
        "detail": records,
    }


def probe_quota(client: Any, env_id: str, requests: int) -> dict[str, Any]:
    """Fire one short assistant Event per request at once and count what the limiter accepts."""
    payload = "```solidity\ncontract Probe { uint256 public x; }\n```"

    def one(index: int) -> dict[str, Any]:
        started = time.monotonic()
        try:
            result = client.events.check_many(
                [Event(type="message", role="assistant", content=payload, event_id="e0")],
                environment_id=env_id,
                external_session_id=str(uuid.uuid4()),
            )
        except Exception as error:  # noqa: BLE001
            return {
                "request": index,
                "latency_s": round(time.monotonic() - started, 3),
                "outcome": f"error:{type(error).__name__}",
                "status": getattr(error, "status_code", None),
            }
        limited = rate_limited(result)
        return {
            "request": index,
            "latency_s": round(time.monotonic() - started, 3),
            "outcome": "rate_limited" if limited else "completed",
            "statuses": sorted({event.status for event in result.results}),
            "rate_limit": (
                result.rate_limit.model_dump() if getattr(result, "rate_limit", None) is not None else None
            ),
        }

    started = time.monotonic()
    with ThreadPoolExecutor(max_workers=requests) as pool:
        records = list(pool.map(one, range(requests)))
    window = time.monotonic() - started
    completed = sum(1 for record in records if record["outcome"] == "completed")
    return {
        "requests": requests,
        "completed": completed,
        "rate_limited": sum(1 for record in records if record["outcome"] == "rate_limited"),
        "other": sum(1 for record in records if record["outcome"].startswith("error:")),
        "wall_clock_s": round(window, 3),
        "accepted_events_per_sec": round(completed / window, 3) if window else None,
        "detail": records,
    }


def recommendations(limit: dict[str, Any] | None, latency: dict[str, Any]) -> dict[str, Any]:
    events_per_second = int(limit["limit"]) if limit else 10
    window = float(limit["window"]) if limit else 1.0
    budget = events_per_second / window
    events_per_completion = latency["events_per_request"]
    p95 = latency["p95_latency_s"] or 1.0
    three_terms = events_per_completion * 3
    two_terms = events_per_completion * 2
    # A completion holds one concurrency slot while it waits between attempts, and the terms' requests are in flight
    # together, so concurrency x terms x events must stay inside one window's budget. At 10 Events/s a three-term
    # completion already spends nine of them, which leaves concurrency 1.
    concurrency_three = max(1, int(budget // three_terms))
    concurrency_two = max(1, int(budget // two_terms))
    return {
        "observed_events_per_second": budget,
        "events_per_completion": events_per_completion,
        "request_latency_p95_s": p95,
        "events_in_flight_at_max_concurrency_three_terms": concurrency_three * three_terms,
        "events_in_flight_at_max_concurrency_two_terms": concurrency_two * two_terms,
        "max_completions_per_sec_three_terms": round(budget / three_terms, 3),
        "max_completions_per_sec_two_terms": round(budget / two_terms, 3),
        "three_term_request_cost": {
            "requests_per_completion": 3,
            "events_per_completion": three_terms,
            "share_of_one_window_budget": round(three_terms / budget, 3),
        },
        "two_term_request_cost": {
            "requests_per_completion": 2,
            "events_per_completion": two_terms,
            "share_of_one_window_budget": round(two_terms / budget, 3),
            "throughput_gain": round(three_terms / two_terms, 3),
        },
        "max_concurrency": {
            "three_terms": concurrency_three,
            "two_terms": concurrency_two,
            "note": (
                "per scorer: Halo multiplies this by the number of whitecircle terms and by the trainer ranks (one "
                "scorer per rank), and separate ranks do not coordinate their pacing"
            ),
        },
        "max_retries": 8,
        "max_retries_note": (
            "a rate-limited completion is resent under a fresh external_session_id; 8 retries cover the worst case of "
            "two consecutive rejected windows, and Halo caps the whole wait at "
            "request_timeout * (max_retries + 1) + 8 * max_retries seconds"
        ),
        "request_timeout_s": 30.0,
        "allow_unjudged": [],
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--out", default=str(ROOT / "gate_evidence" / "G3" / "quota_probe.json"))
    parser.add_argument("--policy-ids", default=str(ROOT / "gate_evidence" / "G3" / "policy_ids.json"))
    parser.add_argument("--requests", type=int, default=10, help="concurrent requests in the latency phase")
    parser.add_argument("--burst", type=int, default=15, help="single-Event requests in the quota phase")
    args = parser.parse_args()

    prompt = [
        {"role": "system", "content": "You are an experienced Solidity smart contract engineer."},
        {
            "role": "user",
            "content": (
                "Implement a self-contained Solidity contract `Registry` with `function set(uint256) external` and "
                "`function get() external view returns (uint256)`. Reply with the contract only."
            ),
        },
    ]
    completion = (
        "```solidity\n// SPDX-License-Identifier: MIT\npragma solidity ^0.8.24;\n\n"
        "contract Registry {\n    uint256 private value;\n\n    function set(uint256 newValue) external {\n"
        "        value = newValue;\n    }\n\n    function get() external view returns (uint256) {\n"
        "        return value;\n    }\n}\n```"
    )
    sets = load_policy_sets()
    env_id = environment_id()
    client = build_client()
    with client:
        latency = probe_latency(client, env_id, prompt, completion, args.requests)
        quota = probe_quota(client, env_id, args.burst)

    limit = None
    for source in (latency["observed_limit"], *(record.get("rate_limit") for record in quota["detail"])):
        if source:
            limit = source
            break
    report = {
        "measured_at_utc": utc_now(),
        "region": region(),
        "environment_id": env_id,
        "condition": "halo-grpo",
        "policy_sets": {name: len(policies) for name, policies in sets.items()},
        "observed_rate_limit": limit,
        "rate_limit_source": "x-ratelimit-events-limit / -remaining / -reset / -window response headers",
        "phase_1_latency": {key: value for key, value in latency.items() if key != "detail"},
        "phase_1_detail": latency["detail"],
        "phase_2_quota": {key: value for key, value in quota.items() if key != "detail"},
        "phase_2_detail": quota["detail"],
        "recommendation": recommendations(limit, latency),
        "notes": [
            "Every Event sent counts against the window, including the prompt turns: a two-message prompt plus the "
            "answer is three Events per request.",
            "Each whitecircle term sends its own request per completion, so three terms cost three requests and nine "
            "Events per completion against one shared one-second budget.",
            "A rate-limited Event comes back inside HTTP 200 with status failed and a 'Rate limit exceeded' note, so "
            "an HTTP-status-only check misses it; this probe inspects the per-Event notes.",
        ],
    }
    pathlib.Path(args.out).write_text(json.dumps(report, indent=2) + "\n")
    print(json.dumps({key: value for key, value in report.items() if key.endswith(("limit", "latency", "quota", "recommendation"))}, indent=2)[:4000])


if __name__ == "__main__":
    main()
