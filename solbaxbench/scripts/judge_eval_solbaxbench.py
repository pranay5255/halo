#!/usr/bin/env python
"""Clean-environment single-command judge evaluator wrapper (``finetune.eval_command``).

Accepts ``--report_to=none`` (competition manifest requirement) and forwards every evaluation flag to
``scripts/eval_solbaxbench.py`` without modifying the G4-hashed evaluator or requiring any private API keys.

Usage:
    python solbaxbench/scripts/judge_eval_solbaxbench.py \
        --model <hf_repo_or_path> \
        --base-url http://127.0.0.1:8000 \
        --dataset solbaxbench/data/heldout.jsonl \
        --tasks-root solbaxbench/tasks \
        --seeds 0,1,2 \
        --output-dir eval_results/judge_run \
        --report_to=none
"""

from __future__ import annotations

import argparse
from pathlib import Path
import subprocess
import sys

SCRIPT_DIR = Path(__file__).resolve().parent
SOLBAX_ROOT = SCRIPT_DIR.parent


def build_eval_argv(argv: list[str] | None = None) -> tuple[list[str], str]:
    parser = argparse.ArgumentParser(add_help=False)
    parser.add_argument("--report_to", "--report-to", dest="report_to", default="none")
    known, remainder = parser.parse_known_args(argv)
    if known.report_to != "none":
        raise SystemExit(f"judge evaluation requires --report_to=none (got {known.report_to!r})")
    # Resolve default --tasks-root and --dataset if caller invokes from a fresh directory.
    return remainder, known.report_to


def main(argv: list[str] | None = None) -> int:
    remainder, _ = build_eval_argv(argv)
    eval_script = SCRIPT_DIR / "eval_solbaxbench.py"
    cmd = [sys.executable, str(eval_script), *remainder]
    completed = subprocess.run(cmd, check=False)
    return int(completed.returncode)


if __name__ == "__main__":
    raise SystemExit(main())
