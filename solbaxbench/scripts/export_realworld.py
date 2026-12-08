"""Export admitted real-world extension packages to an eval-only JSONL for scripts/eval_solbaxbench.py.

Usage: python scripts/export_realworld.py
Then:  python scripts/eval_solbaxbench.py --dataset extensions/realworld/realworld.jsonl \
           --tasks-root extensions/realworld/tasks --output-dir <dir> ...

Rows use the frozen prompt contract (scripts/prompt_contract.render_prompt), so a model sees a
real-world task exactly as it sees a SolBaxBench task.
"""

import argparse
import hashlib
import json
from pathlib import Path

if __package__:
    from .synthesize_realworld import build_rw_split
    from .task_package import load_task, package_paths
else:
    from synthesize_realworld import build_rw_split
    from task_package import load_task, package_paths


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--candidates", type=Path, default=Path("extensions/realworld/candidates.json"))
    parser.add_argument("--tasks-root", type=Path, default=Path("extensions/realworld/tasks"))
    parser.add_argument("--output", type=Path, default=Path("extensions/realworld/realworld.jsonl"))
    args = parser.parse_args()

    split = build_rw_split(json.loads(args.candidates.read_text(encoding="utf-8")))
    rows = []
    for path in package_paths(args.tasks_root):
        task = load_task(path, split, render=True)  # re-runs the frozen prompt linter
        rows.append({
            "prompt": task.prompt,
            "task_id": task.spec["task_id"],
            "archetype": task.spec["archetype"],
            "split": task.spec["split"],
            "task_path_sha256": hashlib.sha256(str(path).encode()).hexdigest(),
        })
    rows.sort(key=lambda row: row["task_id"])
    payload = "".join(json.dumps(row, ensure_ascii=False) + "\n" for row in rows)
    args.output.write_text(payload, encoding="utf-8")
    families = sorted({row["archetype"] for row in rows})
    print(json.dumps({"output": str(args.output), "rows": len(rows), "families": len(families),
                      "sha256": hashlib.sha256(payload.encode()).hexdigest()}, indent=2))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
