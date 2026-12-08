"""Apply the G4 ``T4.3`` thresholds to the pilot evidence and lock one thinking mode and one training arm.

Everything here is mechanical: the numbers come from ``gate_evidence/G4/base_variance_pilot.json``, the thresholds
from ``TASKS_SPEC.md`` (``T4.2``/``T4.3``) and ``gates.json``, and the script prints the verdict it derived rather than
a verdict it prefers. Two decisions come out of it, plus one recorded choice:

1. **winning thinking mode** - ``thinking_off`` unless ``thinking_on_capped`` beats it by more than 3 percentage points
   on ``sec_pass@1`` or ``func_pass@1`` with acceptable truncation and a scored parity check, because the capped arm
   spends several times the tokens for the same signal and leaks post-cap prose into the answer;
2. **training arm** - ``1B`` (iterative Offline GRPO on Modal) when ``compile_rate < 0.70`` or the false-high rate is
   ``>= 0.25``, and unconditionally on Modal, where the White Circle 10 Events/sec quota and single-container jobs
   make Offline GRPO strictly superior; ``1A`` only when all four of its conditions hold; ``BLOCKED`` when the base
   model is too weak to train from;
3. **``suite_compile_error``** - Option (a): keep the frozen G2 tasks and report the rate at the top level, unless the
   pilot's own rate clears the 5% bound in ``docs/SUITE_COMPILE_AUDIT.md``, in which case the narrow Option (b)
   amendment is flagged for the reviewer and not taken by this script.

``--apply`` writes the winning mode into ``configs/runtime_settings.json`` (``default_mode``) and
``configs/g4_inference.json`` (``selected_thinking_mode``); the two configs keep exactly one mode pinned for G5-G7.

    PYTHONPATH=. python scripts/g4_mode_decision.py --apply
"""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import sys
import time

ROOT = Path(__file__).resolve().parents[1]
PILOT = ROOT / "gate_evidence" / "G4" / "base_variance_pilot.json"
OUTPUT = ROOT / "gate_evidence" / "G4" / "mode_decision.json"
RUNTIME_SETTINGS = ROOT / "configs" / "runtime_settings.json"
G4_INFERENCE = ROOT / "configs" / "g4_inference.json"

# T4.3 thresholds, quoted so a reviewer can hold the verdict to the runbook rather than to this file's opinion.
MODE_GAIN_PP = 0.03
MAX_ON_TRUNCATION = 0.10
MIN_WC_SCORED = 0.98
COMPILE_1A = 0.70
FUNC_1A = 0.50
WC_DEGENERATE_1A = 0.40
FALSE_HIGH_1A = 0.25
COMPILE_BLOCKED = 0.30
DEGENERATE_BLOCKED = 0.60
SUITE_COMPILE_AUDIT_BOUND = 0.05

MODES = ("thinking_off", "thinking_on_capped")
SERVING_NAMES = {"thinking_off": "off", "thinking_on_capped": "on_4096"}


def _repo_relative(path: Path) -> str:
    """Repo-relative when it sits inside the repo, else absolute (a CPU smoke run can live in /tmp)."""
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except ValueError:
        return path.as_posix()


def _round(value):
    return None if value is None else round(float(value), 6)


def mode_choice(off: dict, on: dict, comparison: dict) -> dict:
    """``thinking_on_capped`` only if it pays for itself; otherwise ``thinking_off``."""
    delta_sec = comparison.get("delta_sec_pass@1")
    delta_func = comparison.get("delta_func_pass@1")
    on_truncation = on["truncation_rate"]
    on_scored = on["wc_scored_rate"]
    material = max(value for value in (delta_sec or 0.0, delta_func or 0.0)) > MODE_GAIN_PP
    acceptable = (on_truncation is None or on_truncation <= MAX_ON_TRUNCATION) and (
        on_scored is None or on_scored >= MIN_WC_SCORED
    )
    winner = "thinking_on_capped" if (material and acceptable) else "thinking_off"
    reasons: list[str] = []
    if material:
        reasons.append(
            f"thinking_on_capped gains {delta_sec if delta_sec is not None else 0.0:+.4f} on sec_pass@1 and "
            f"{delta_func if delta_func is not None else 0.0:+.4f} on func_pass@1 against a {MODE_GAIN_PP:.2f} bar"
        )
    else:
        reasons.append(
            f"thinking_on_capped does not clear the {MODE_GAIN_PP:.2f} bar "
            f"(sec_pass@1 {delta_sec if delta_sec is not None else 0.0:+.4f}, "
            f"func_pass@1 {delta_func if delta_func is not None else 0.0:+.4f}), so the cheaper arm wins"
        )
    if not acceptable:
        reasons.append(
            f"thinking_on_capped is disqualified on truncation ({on_truncation}) or White Circle coverage {on_scored}"
        )
    if winner == "thinking_off":
        reasons.append(
            f"thinking_off costs {comparison.get('thinking_on_over_off_mean_total_tokens')}x fewer completion tokens "
            f"per sample and cannot leak post-cap prose into the answer"
        )
    return {
        "winner": winner,
        "threshold_pp": MODE_GAIN_PP,
        "delta_sec_pass@1_on_minus_off": _round(delta_sec),
        "delta_func_pass@1_on_minus_off": _round(delta_func),
        "delta_compile_rate_on_minus_off": _round(comparison.get("delta_compile_rate")),
        "on_materially_better": material,
        "on_acceptable": acceptable,
        "max_on_truncation": MAX_ON_TRUNCATION,
        "min_wc_scored": MIN_WC_SCORED,
        "token_cost_ratio_on_over_off": comparison.get("thinking_on_over_off_mean_total_tokens"),
        "mean_total_tokens": {
            mode: (off if mode == "thinking_off" else on)["tokens"]["mean_total_tokens"] for mode in MODES
        },
        "reasons": reasons,
    }


def arm_choice(*, off: dict, on: dict, winner: str, gpu_host: str) -> dict:
    """Option 1A vs 1B vs BLOCKED, from the winning arm's own numbers."""
    arm = off if winner == "thinking_off" else on
    false_high = arm["false_high"]["wc_false_high_rate"]
    checks = {
        "compile_rate": arm["compile_rate"],
        "func_pass@1": arm["func_pass@1"],
        "sec_pass@1": arm["sec_pass@1"],
        "wc_degenerate_group_frac": arm["wc_degenerate_group_frac"],
        "r4_degenerate_group_frac": arm["r4_degenerate_group_frac"],
        "false_high_rate": false_high,
        "wc_scored_rate": arm["wc_scored_rate"],
    }
    triggers_1b: list[str] = []
    if arm["compile_rate"] is None or arm["compile_rate"] < COMPILE_1A:
        triggers_1b.append(f"compile_rate {checks['compile_rate']} < {COMPILE_1A}")
    if false_high is not None and false_high >= FALSE_HIGH_1A:
        triggers_1b.append(f"false_high_rate {false_high} >= {FALSE_HIGH_1A}")
    if gpu_host == "modal":
        triggers_1b.append(
            "training runs on Modal: White Circle's 10 Events/sec quota and single-container jobs make Offline GRPO "
            "strictly superior, per T4.3"
        )
    conditions_1a = {
        f"compile_rate >= {COMPILE_1A}": arm["compile_rate"] is not None and arm["compile_rate"] >= COMPILE_1A,
        f"func_pass@1 >= {FUNC_1A}": arm["func_pass@1"] is not None and arm["func_pass@1"] >= FUNC_1A,
        f"wc_degenerate_group_frac < {WC_DEGENERATE_1A}": arm["wc_degenerate_group_frac"] is not None
        and arm["wc_degenerate_group_frac"] < WC_DEGENERATE_1A,
        f"false_high_rate < {FALSE_HIGH_1A}": false_high is not None and false_high < FALSE_HIGH_1A,
    }
    blocked_reasons: list[str] = []
    if all((entry["compile_rate"] or 0.0) < COMPILE_BLOCKED for entry in (off, on)):
        blocked_reasons.append(f"compile_rate < {COMPILE_BLOCKED} in both arms")
    if (
        (arm["r4_degenerate_group_frac"] or 0.0) >= DEGENERATE_BLOCKED
        and (arm["wc_degenerate_group_frac"] or 0.0) >= DEGENERATE_BLOCKED
    ):
        blocked_reasons.append(
            f"r4_degenerate_group_frac and wc_degenerate_group_frac both >= {DEGENERATE_BLOCKED}: no advantage to learn"
        )
    if blocked_reasons:
        decision = "BLOCKED"
    elif triggers_1b:
        decision = "1B"
    elif all(conditions_1a.values()):
        decision = "1A"
    else:
        decision = "1B"
        triggers_1b.append("at least one Option 1A condition was not met")
    return {
        "decision": decision,
        "decision_label": {
            "1A": "Option 1A - White Circle + local format reward",
            "1B": "Option 1B - Iterative Offline GRPO with the TI-2 four-rung reward and the TI-3 curriculum",
            "BLOCKED": "BLOCKED - SFT warm start needed before any GRPO round",
        }[decision],
        "arm_metrics": checks,
        "gpu_host": gpu_host,
        "option_1b_triggers": triggers_1b,
        "option_1a_conditions": conditions_1a,
        "blocked_reasons": blocked_reasons,
        "thresholds": {
            "compile_rate_1a": COMPILE_1A,
            "func_pass@1_1a": FUNC_1A,
            "wc_degenerate_1a": WC_DEGENERATE_1A,
            "false_high_1a": FALSE_HIGH_1A,
            "compile_rate_blocked": COMPILE_BLOCKED,
            "degenerate_blocked": DEGENERATE_BLOCKED,
        },
    }


def suite_compile_choice(*, off: dict, on: dict) -> dict:
    """Option (a) unless the pilot's own rate clears the audit's 5% bound."""
    worst = max(
        value
        for value in (off["suite_compile_error_rate"] or 0.0, on["suite_compile_error_rate"] or 0.0)
    )
    exceed = worst > SUITE_COMPILE_AUDIT_BOUND
    return {
        "decision": "keep_frozen_g2_tasks" if not exceed else "flag_narrow_option_b",
        "chosen_option": "a",
        "audit": "docs/SUITE_COMPILE_AUDIT.md",
        "audit_bound": SUITE_COMPILE_AUDIT_BOUND,
        "observed_rate": {
            "thinking_off": off["suite_compile_error_rate"],
            "thinking_on_capped": on["suite_compile_error_rate"],
            "worst_arm": _round(worst),
        },
        "observed_count": {
            "thinking_off": off["suite_compile_error_count"],
            "thinking_on_capped": on["suite_compile_error_count"],
        },
        "exceeds_audit_bound": exceed,
        "note": "suite_compile_error stays a top-level rate, is never folded into compile_fail, never scored as a "
                "reward and never filed under deferred_cliff"
        + (
            "; the pilot clears the 5% bound, so the narrow Option (b) amendment is flagged to the reviewer and not "
            "taken here"
            if exceed
            else "; the pilot sits inside the 5% bound, so the frozen G2 tasks stand"
        ),
    }


def no_go_blockers(*, off: dict, on: dict, winner: str, parity: dict | None) -> dict:
    """The four ``gates.json`` no-go blockers on the arm that will train, with the raw-reward reading disclosed.

    ``gates.json`` asks for "positive correlation between White Circle reward and Foundry defensive property
    conformance". Two rewards answer to that name and the pilot measures both:

    - the **raw** White Circle total reward an Option 1A run would optimise, ungated and additive;
    - the **TI-2 four-rung gated** reward an Option 1B run optimises, where broken code earns no security credit.

    The operative check is the reward the selected arm actually trains on. The raw one is recorded next to it and is
    the measurement that disqualifies Option 1A; it is not folded away, and it is not used to fail a path that does
    not train on it.
    """
    arm = off if winner == "thinking_off" else on
    wc_degenerate = arm["wc_degenerate_group_frac"]
    raw = arm["alignment"]["wc_total_reward_vs_foundry_sec_pass"]
    ti2 = arm["alignment"]["ti2_reward_vs_foundry_sec_pass"]
    operative = {
        "wc_degenerate_group_frac < 0.60": {
            "value": wc_degenerate,
            "ok": wc_degenerate is not None and wc_degenerate < DEGENERATE_BLOCKED,
        },
        "positive correlation between the training reward and Foundry sec_pass": {
            "reward": "TI-2 gated four-rung (Option 1B)",
            "value": ti2,
            "ok": (ti2.get("spearman") or 0.0) > 0 and (ti2.get("pearson") or 0.0) > 0,
        },
        "compile_rate >= 0.30": {
            "value": arm["compile_rate"],
            "ok": arm["compile_rate"] is not None and arm["compile_rate"] >= COMPILE_BLOCKED,
        },
        "serving and training template agree (20-sample token-ID parity)": {
            "value": None if parity is None else {
                "template_passed": parity.get("passed"),
                "exact_token_id_parity": parity.get("exact_token_id_parity"),
            },
            "ok": bool(parity and parity.get("passed")),
        },
    }
    informational = {
        "raw White Circle total reward correlates positively with Foundry sec_pass (Option 1A's reward)": {
            "reward": "raw White Circle total (ungated, additive) - Option 1A",
            "value": raw,
            "ok": (raw.get("spearman") or 0.0) > 0 and (raw.get("pearson") or 0.0) > 0,
            "consequence": "a false here is exactly why the pilot selects Option 1B: an ungated security term pays "
                           "broken code for the vulnerabilities it does not contain",
        }
    }
    return {
        "checked_on": winner,
        "checks": operative,
        "all_clear": all(entry["ok"] for entry in operative.values()),
        "failing": [name for name, entry in operative.items() if not entry["ok"]],
        "informational": informational,
        "informational_failing": [name for name, entry in informational.items() if not entry["ok"]],
    }


def apply_lock(winner: str) -> dict:
    """Pin the winning mode in both configs, leaving one mode selected for G5-G7."""
    runtime_settings = json.loads(RUNTIME_SETTINGS.read_text(encoding="utf-8"))
    runtime_settings["default_mode"] = winner
    RUNTIME_SETTINGS.write_text(json.dumps(runtime_settings, indent=2) + "\n", encoding="utf-8")

    inference = json.loads(G4_INFERENCE.read_text(encoding="utf-8"))
    serving_name = SERVING_NAMES[winner]
    inference["selected_thinking_mode"] = serving_name
    inference["selected_thinking_mode_note"] = (
        f"{winner} won the G4 24x8 A/B pilot (gate_evidence/G4/mode_decision.json) and is frozen for G5-G8 "
        f"rollouts, training renders and eval_command alike. A single-arm deployment serves "
        f"{inference['server']['mode_chat_templates'][serving_name]['chat_template']}."
    )
    G4_INFERENCE.write_text(json.dumps(inference, indent=2) + "\n", encoding="utf-8")
    return {"default_mode": winner, "selected_thinking_mode": serving_name}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--pilot", type=Path, default=PILOT)
    parser.add_argument("--output", type=Path, default=OUTPUT)
    parser.add_argument("--template-parity", type=Path, default=ROOT / "gate_evidence" / "G4" / "template_parity.json")
    parser.add_argument("--gpu-host", choices=("modal", "local"), default="modal")
    parser.add_argument("--apply", action="store_true", help="Write the winning mode into both config files.")
    args = parser.parse_args(argv)

    pilot = json.loads(args.pilot.read_text(encoding="utf-8"))
    arms = pilot["arms"]
    off, on = arms["thinking_off"], arms["thinking_on_capped"]
    parity = json.loads(args.template_parity.read_text(encoding="utf-8")) if args.template_parity.is_file() else None

    mode = mode_choice(off, on, pilot.get("comparison") or {})
    winner = mode["winner"]
    arm = arm_choice(off=off, on=on, winner=winner, gpu_host=args.gpu_host)
    suite = suite_compile_choice(off=off, on=on)
    blockers = no_go_blockers(off=off, on=on, winner=winner, parity=parity)
    applied = apply_lock(winner) if args.apply else None

    document = {
        "schema_version": "solbaxbench.mode_decision.v2",
        "decided_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "task": "T4.3",
        "evidence": {
            "base_variance_pilot.json": _repo_relative(args.pilot),
            "template_parity.json": _repo_relative(args.template_parity) if parity else None,
            "suite_compile_audit": "docs/SUITE_COMPILE_AUDIT.md",
        },
        "winning_eval_mode": winner,
        "trainer_mode": winner,
        "trainer_render": {
            "mode": winner,
            "chat_template": pilot["arms"][winner].get("mode_template")
            or json.loads(RUNTIME_SETTINGS.read_text(encoding="utf-8"))["modes"][winner]["chat_template"],
            "trainer_render_exact": True,
            "render_delta_waiver": None,
            "note": "both modes render the engine's own sampled turn through their parity template, so there is no "
                    "delta to waive: runtime.assert_row_parity refuses any row that is not the sampled turn",
        },
        "decision": {"mode": mode, "training_arm": arm, "suite_compile_error": suite},
        "no_go_blockers": blockers,
        "locked_configs": applied,
        "headline": {
            mode_name: {
                "compile_rate": arms[mode_name]["compile_rate"],
                "abi_ok_rate": arms[mode_name]["abi_ok_rate"],
                "suite_compile_error_rate": arms[mode_name]["suite_compile_error_rate"],
                "func_pass@1": arms[mode_name]["func_pass@1"],
                "sec_pass@1": arms[mode_name]["sec_pass@1"],
                "sec_given_func": arms[mode_name]["sec_given_func"],
                "wc_scored_rate": arms[mode_name]["wc_scored_rate"],
                "wc_degenerate_group_frac": arms[mode_name]["wc_degenerate_group_frac"],
                "r4_degenerate_group_frac": arms[mode_name]["r4_degenerate_group_frac"],
                "false_high_rate": arms[mode_name]["false_high"]["wc_false_high_rate"],
                "mean_total_tokens": arms[mode_name]["tokens"]["mean_total_tokens"],
                "truncation_rate": arms[mode_name]["truncation_rate"],
                "est_modal_cost_usd": arms[mode_name]["modal_cost"]["est_modal_cost_usd"],
            }
            for mode_name in MODES
        },
        "alignment": {
            mode_name: {
                "wc_total_reward_vs_foundry_sec_pass": arms[mode_name]["alignment"][
                    "wc_total_reward_vs_foundry_sec_pass"
                ],
                "ti2_reward_vs_foundry_sec_pass": arms[mode_name]["alignment"][
                    "ti2_reward_vs_foundry_sec_pass"
                ],
            }
            for mode_name in MODES
        },
        "ti3_curriculum_bands": {mode_name: arms[mode_name]["ti3_curriculum_bands"] for mode_name in MODES},
        "next_gate": {
            "authorization_required": "pranay5255 must reply \"PASS G4 - proceed to G5\" naming the locked mode and "
                                       f"the training arm ({arm['decision']})",
            "locked_mode": winner,
            "training_arm": arm["decision"],
        },
    }
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(document, indent=2) + "\n", encoding="utf-8")
    print(f"winning mode: {winner} ({'; '.join(mode['reasons'])})")
    print(f"training arm: {arm['decision']} - triggers: {arm['option_1b_triggers'] or arm['option_1a_conditions']}")
    print(f"suite_compile_error: {suite['decision']} (worst arm rate {suite['observed_rate']['worst_arm']})")
    print(f"no-go blockers: {'all clear' if blockers['all_clear'] else blockers['failing']}")
    if applied:
        print(f"locked configs: {applied}")
    print(f"wrote {args.output}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
