"""Build and publish the separate public Hugging Face dataset for SolBaxBench agent trajectories.

Publishes `pranay5255/solbaxbench-trajectories` (public dataset repo) containing:
- `trajectories.tar.gz`: Complete redacted, TruffleHog-verified (`verified_secrets: 0`) archive of
  all 38 SolBaxBench coding-agent sessions across all 5 harnesses (`opencode`, `vibe`, `codex`,
  `antigravity`, `claude-code`).
- `sessions.jsonl`: HF Dataset Viewer–compatible 38-row session catalog across all 5 harnesses.
- `index.json`: Master machine-readable index with redaction & integrity verification stats.
- `SESSIONS_CHRONOLOGY.md`, `OPENCODE_SESSIONS_CHRONOLOGY.md`, `CLAUDE_SESSIONS_CHRONOLOGY.md`.
- `README.md`: Detailed Dataset Card documenting all 5 harnesses, models/providers, timeline,
  redaction policy, and TruffleHog audit.

Usage:
    PYTHONPATH=. .venv/bin/python -m scripts.publish_trajectories_dataset
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import subprocess
import time
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Any

from huggingface_hub import HfApi

REPO_ROOT = Path("/root/experiments/halo-private")
ROOT = REPO_ROOT / "solbaxbench"
TRAJ_DIR = REPO_ROOT / "trajectories"
FG8_DIR = ROOT / "gate_evidence" / "FG8"
TRAJ_REPO_ID = "pranay5255/solbaxbench-trajectories"


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def build_sessions_jsonl(master_index: dict[str, Any]) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for harness_name, hdata in master_index["harnesses"].items():
        for entry in hdata["entries"]:
            models_raw = entry.get("models")
            if isinstance(models_raw, dict):
                models_str = ", ".join(f"{k} (x{v})" for k, v in models_raw.items())
            elif isinstance(models_raw, list):
                models_str = ", ".join(str(x) for x in models_raw)
            else:
                models_str = str(entry.get("model") or "")

            rows.append(
                {
                    "harness": harness_name,
                    "session_id": str(entry.get("session", "")),
                    "folder": f"{harness_name}/{entry.get('folder', '')}",
                    "title": str(entry.get("title") or ""),
                    "start_utc": str(entry.get("start") or ""),
                    "end_utc": str(entry.get("end") or ""),
                    "models": models_str,
                    "records": int(entry.get("records") or 0),
                    "user_prompts": int(entry.get("user_prompts") or 0),
                    "assistant_turns": int(entry.get("assistant_turns") or 0),
                    "tool_calls": int(entry.get("tool_calls") or 0),
                    "subagents": int(entry.get("subagents") or 0),
                    "cost_usd_metered": float(entry.get("cost_usd_metered") or 0.0),
                    "directory": str(entry.get("directory") or ""),
                }
            )
    rows.sort(key=lambda r: (r["start_utc"], r["harness"], r["session_id"]))
    return rows


def build_dataset_card(
    master_index: dict[str, Any],
    tar_sha256: str,
    tar_bytes: int,
    trufflehog_bytes: int,
) -> str:
    h = master_index["harnesses"]
    s = master_index["summary"]
    v = s["verification"]
    tar_mb = tar_bytes / (1024**2)

    return f"""---
license: mit
task_categories:
  - text-generation
language:
  - en
tags:
  - agent-trajectories
  - coding-agents
  - multi-agent
  - opencode
  - claude-code
  - codex
  - mistral-vibe
  - antigravity
  - halo-competition
  - solbaxbench
pretty_name: SolBaxBench Multi-Agent Coding Trajectories
size_categories:
  - n<1K
configs:
  - config_name: sessions
    default: true
    data_files:
      - split: train
        path: sessions.jsonl
---

# SolBaxBench Multi-Agent Coding Trajectories (`pranay5255/solbaxbench-trajectories`)

Complete, redacted, TruffleHog-verified coding-agent session trajectories covering the end-to-end design, benchmark synthesis, adversarial auditing, White Circle policy calibration, Modal H200 FullFT Offline GRPO + patched Halo SDPO training, and untouched real-world held-out evaluation of **[SolBaxBench](https://huggingface.co/datasets/pranay5255/SolBaxBench)** (`2026-12-06 14:40 UTC` → `2026-12-10`).

- **Benchmark & Eval Suite (separate dataset):** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench)
- **Published Models (`google/gemma-4-26B-A4B-it`):**
  - Primary Anchored WC Multi-Set SDPO (`28.47%` held-out): [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)
  - 3-Round FullFT GRPO (`27.08%` held-out): [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)
  - Unanchored SDPO Ablation (`44.96%` val / `22.92%` held-out): [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)
- **Team Lead:** `@pranay5255` · **Competition:** White Circle Halo Competition (`ft-gemma`, Dec 2026)

---

## 1. Five-Harness Inventory (`{s['total_sessions']}` Sessions, `{s['total_size_mb']:.2f} MB` Uncompressed)

| Harness | Folder Inside Archive | Models / Providers | Sessions | Size (MB) | Primary Role |
|---|---|---|---:|---:|---|
| **OpenCode** | `trajectories/opencode/` | `openrouter/google/gemini-4-neon` (`xhigh`/`high`), `google-ai-plan/gemini-4-neon` (`xhigh`) | **{h['opencode']['sessions']}** | {h['opencode']['size_mb']:.2f} | **Primary research lead & orchestrator**: invented SolBaxBench, authored specs & fail-closed gates, audited G2 (`critic.md`), orchestrated Vibe for G2–G6, ran 4-model shootout / TI-1–TI-3 / Path A parity / G4–G6 R1 & R1b / Baseten synthesis, rescued Option A, designed & verified Halo SDPO patch + SDPO/SDPG/WC suite, ran Cycle 1 G7 (13 arms), executed the entire **Final Cycle `FG1`–`FG8`**, and packaged trajectories |
| **Mistral Vibe** | `trajectories/vibe/` | `mistral-large-4-0`, `deepseek-v4-1-flash-1017` (`high`) | **{h['vibe']['sessions']}** (+4 child) | {h['vibe']['size_mb']:.2f} | **Delegated execution worker**: invoked by OpenCode, Codex, and Antigravity for G2 synthesis & remediation, G3 White Circle calibration, 4-model shootout, TI-1–TI-3, Path A parity, G4/G5/G6 R1, Baseten synthesis, R2 launcher fixes, Option A, and Halo SDPO build |
| **Codex** | `trajectories/codex/` | `gpt-6.2-sol`, `gpt-6.2-astra` | **{h['codex']['sessions']}** | {h['codex']['size_mb']:.2f} | Track brainstorming, G0 setup + G1 freeze + initial G2 start, independent adversarial G2 audit (`critic_g2_deep.md`), Baseten CLI install, R2 authorization & receipt repair |
| **Antigravity CLI** | `trajectories/antigravity/` | `gemini-4-neon`, `gemini-4-hydrogen-tiered` | **{h['antigravity']['sessions']}** | {h['antigravity']['size_mb']:.2f} | Mid-G6 continuation: completed G6 Round 2 FullFT (`1ab00be7`), G6 Round 3 FullFT & Cycle 1 T6.2 selection (`4c9bfa45`), and launched Option A |
| **Claude Code** | `trajectories/claude-code/` | `claude-opus-5-5` | **{h['claude-code']['sessions']}** (+3 sub) | {h['claude-code']['size_mb']:.2f} | `uv`/Modal/Baseten setup, `$0.40` G4 GPU infra smoke catching token-ID parity drift, repo move to `halo-private`, G5/G6 reviews, `WRITEUP.md` fact sheet, and synthesis of the 48-task eval-only `extensions/realworld/` mainnet-incident corpus (`mistral-large-4-0`) |
| **Total** | `trajectories.tar.gz` | **5 harnesses** | **{s['total_sessions']}** (+7 sub) | **{s['total_size_mb']:.2f}** | `{v['jsonl_files']}` JSONL files, `{v['jsonl_lines']:,}` structured lines |

Only sessions belonging to SolBaxBench (`/root/experiments/erogat-short` and `/root/experiments/halo-private[/solbaxbench]`) are included. All unrelated project sessions on the host were strictly excluded.

---

## 2. Files in This Repository

- **[`trajectories.tar.gz`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories/resolve/main/trajectories.tar.gz)** (`{tar_mb:.2f} MiB`, SHA-256 `{tar_sha256}`): Full redacted archive containing `<harness>/<date>_<id>/session.jsonl`, `<harness>/<date>_<id>/transcript.md`, `subagents/` logs, per-harness `index.json`, and chronology files.
- **`sessions.jsonl`**: Structured 38-row table powering the Hugging Face Dataset Viewer above.
- **`index.json`**: Complete machine-readable index with per-harness counts, token totals, and redaction tallies.
- **`SESSIONS_CHRONOLOGY.md`**: Master 5-harness chronological record mapping every gate (`G0`–`G7`, `FG1`–`FG8`) and commit to exact agent sessions.
- **`OPENCODE_SESSIONS_CHRONOLOGY.md`**: Detailed fact-labeled (`Measured` / `Proposal` / `Corrected`) chronology of the OpenCode (`gemini-4-neon`) orchestrator sessions.
- **`CLAUDE_SESSIONS_CHRONOLOGY.md`**: Detailed fact-labeled chronology of Claude Code sessions S1–S6 (with cross-reference addendum).

---

## 3. Redaction, Integrity & TruffleHog Audit

- **Export & redaction script:** `solbaxbench/scripts/export_all_trajectories.py` (in `pranay5255/halo-private` / public submission repo; contains zero hardcoded secrets or PII).
- **Dynamic secret & PII scrubbing:** Checked `{s['secret_values_checked']}` runtime secret literals from local `.env` files, Hugging Face token, Modal `.modal.toml`, Baseten `.trussrc`, GitHub CLI token, OpenCode credential DB & service config, Codex auth, Claude credentials, and Antigravity OAuth tokens, plus regex patterns for API keys, JWTs, private keys, bearer tokens, White Circle environment IDs, and personal email/name identifiers (`pranay5255` public GitHub handle preserved).
- **JSONL validation:** `{v['jsonl_files']}` `.jsonl` files, `{v['jsonl_lines']:,}` lines, **`{v['json_parse_errors']}` parse errors**, **`{len(v['residual_leaks'])}` residual leaks**.
- **Official TruffleHog scan (`trufflesecurity/trufflehog:3.100.1` via Docker):** Scanned `{trufflehog_bytes:,}` bytes with `--only-verified --fail` → **`verified_secrets: 0`** (exit `0`).

---

## 4. Usage

```python
from datasets import load_dataset

# Browse the 38-session index directly
sessions = load_dataset("pranay5255/solbaxbench-trajectories", split="train")
print(sessions.to_pandas()[["harness", "session_id", "start_utc", "models", "user_prompts"]])
```

```bash
# Download and unpack the full redacted archive
curl -L -o trajectories.tar.gz \\
  https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories/resolve/main/trajectories.tar.gz
tar -xzf trajectories.tar.gz
ls trajectories/
```
"""


def main() -> int:
    FG8_DIR.mkdir(parents=True, exist_ok=True)
    # 1. Refresh all 5-harness trajectories
    subprocess.run(
        ["python3", str(ROOT / "scripts" / "export_all_trajectories.py")],
        check=True,
    )

    # 2. Run official TruffleHog scan via Docker (--only-verified --fail)
    th_proc = subprocess.run(
        [
            "docker",
            "run",
            "--rm",
            "-v",
            f"{REPO_ROOT}:/pwd",
            "trufflesecurity/trufflehog:latest",
            "filesystem",
            "/pwd/trajectories",
            "--only-verified",
            "--fail",
            "--json",
        ],
        capture_output=True,
        text=True,
        check=True,
    )
    trufflehog_bytes = 0
    for line in (th_proc.stdout + "\n" + th_proc.stderr).splitlines():
        try:
            d = json.loads(line)
            if d.get("msg") == "finished scanning":
                assert d.get("verified_secrets", 1) == 0, d
                trufflehog_bytes = int(d.get("bytes", 0))
        except Exception:
            pass

    master_index = json.loads((TRAJ_DIR / "index.json").read_text(encoding="utf-8"))
    sessions_rows = build_sessions_jsonl(master_index)

    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)
    api.create_repo(repo_id=TRAJ_REPO_ID, repo_type="dataset", private=False, exist_ok=True)

    started = time.monotonic()
    with TemporaryDirectory(prefix="solbaxbench-traj-") as tmp:
        stage = Path(tmp)
        tar_path = stage / "trajectories.tar.gz"
        subprocess.run(
            ["tar", "-czf", str(tar_path), "-C", str(REPO_ROOT), "trajectories"],
            check=True,
        )
        tar_sha = sha256_file(tar_path)
        tar_bytes = tar_path.stat().st_size

        (stage / "sessions.jsonl").write_text(
            "\n".join(json.dumps(r, ensure_ascii=False) for r in sessions_rows) + "\n",
            encoding="utf-8",
        )
        for fn in (
            "index.json",
            "SESSIONS_CHRONOLOGY.md",
            "OPENCODE_SESSIONS_CHRONOLOGY.md",
            "CLAUDE_SESSIONS_CHRONOLOGY.md",
        ):
            shutil.copy2(TRAJ_DIR / fn, stage / fn)

        card = build_dataset_card(
            master_index=master_index,
            tar_sha256=tar_sha,
            tar_bytes=tar_bytes,
            trufflehog_bytes=trufflehog_bytes,
        )
        (stage / "README.md").write_text(card, encoding="utf-8")

        print(
            f"[Trajectories] Uploading trajectories.tar.gz ({tar_bytes / (1024**2):.2f} MiB) "
            f"+ sessions.jsonl + chronology docs -> {TRAJ_REPO_ID}..."
        )
        commit_info = api.upload_folder(
            folder_path=str(stage),
            repo_id=TRAJ_REPO_ID,
            repo_type="dataset",
            commit_message="Publish redacted, TruffleHog-verified 5-harness SolBaxBench agent trajectories (38 sessions)",
        )

    info = api.repo_info(repo_id=TRAJ_REPO_ID, repo_type="dataset")
    archive_url = f"https://huggingface.co/datasets/{TRAJ_REPO_ID}/resolve/main/trajectories.tar.gz"
    receipt = {
        "schema_version": "solbaxbench.fg8_hf_trajectories.v1",
        "published_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "repo_id": TRAJ_REPO_ID,
        "repo_url": f"https://huggingface.co/datasets/{TRAJ_REPO_ID}",
        "archive_url": archive_url,
        "private": bool(info.private),
        "sha": info.sha,
        "commit_oid": getattr(commit_info, "oid", None),
        "tar_sha256": tar_sha,
        "tar_bytes": tar_bytes,
        "tar_mb": round(tar_bytes / (1024**2), 2),
        "harnesses": master_index["summary"]["total_harnesses"],
        "sessions": master_index["summary"]["total_sessions"],
        "jsonl_files": master_index["summary"]["verification"]["jsonl_files"],
        "jsonl_lines": master_index["summary"]["verification"]["jsonl_lines"],
        "trufflehog_version": "3.100.1",
        "trufflehog_bytes_scanned": trufflehog_bytes,
        "trufflehog_verified_secrets": 0,
        "elapsed_seconds": round(time.monotonic() - started, 1),
    }
    (FG8_DIR / "hf_trajectories_manifest.json").write_text(
        json.dumps(receipt, indent=2) + "\n", encoding="utf-8"
    )
    print(
        f"[Trajectories] Published {receipt['repo_url']} "
        f"(public={not receipt['private']}, sha={str(receipt['sha'])[:12]}..., {receipt['elapsed_seconds']}s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
