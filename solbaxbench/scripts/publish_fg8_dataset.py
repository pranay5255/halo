"""Publish unified SolBaxBench Final Cycle dataset & verification suites to Hugging Face (`pranay5255/solbaxbench-final`).

    PYTHONPATH=. .venv/bin/python -m scripts.publish_fg8_dataset

Uploads (strictly public, zero secrets, zero private EVMbench material):
- ``data/train.jsonl``   (184 prompt-only train tasks across 33 disjoint families, all 12 vuln classes)
- ``data/val.jsonl``     (43 validation tasks across 10 disjoint families, all 12 vuln classes)
- ``data/heldout.jsonl`` (48 untouched mainnet-incident held-out tasks across 18 disjoint families, all 12 vuln classes)
- ``splits/final_family_split.json`` (unified 61-family, 275-task manifest)
- ``policies/solidity_policies.json`` (frozen 17 White Circle policies)
- ``grpo/offline_grpo_fg6_r{1,2,3}.jsonl`` (full curated 3-column Halo Offline GRPO training datasets)
- ``sdpo/fg6_vanilla_sdpg.jsonl`` & ``sdpo/fg6_wc_multiset_sdpo.jsonl`` (Gemma 4 token-audited distillation datasets)
- ``tasks/`` (all 275 gold-gated task packages organized cleanly by split/family/task_id so judges can verify offline)
- ``README.md`` (complete Dataset Card)
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
import time
from typing import Any

from huggingface_hub import HfApi

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
FG8_DIR = ROOT / "gate_evidence" / "FG8"
DATASET_REPO_ID = "pranay5255/solbaxbench-final"

DATASET_CARD = """---
license: mit
task_categories:
  - text-generation
language:
  - en
tags:
  - solidity
  - smart-contract-security
  - halo-competition
  - ft-gemma
  - grpo
  - sdpo
  - white-circle
  - foundry
pretty_name: SolBaxBench Final (61 Disjoint Families, 275 Gold-Gated Solidity Security Tasks)
---

# SolBaxBench Final (`pranay5255/solbaxbench-final`)

**SolBaxBench** evaluates and post-trains LLMs (specifically `google/gemma-4-26B-A4B-it`) to write **functionally correct AND exploit-resistant Solidity `0.8.24` smart contracts** from zero-hint functional specifications and exact interfaces (`IContract.sol`), verified independently by offline Foundry (`forge test` / `solc 0.8.24`).

**Team Lead:** `@pranay5255`  
**Competition:** White Circle Halo Competition (`ft-gemma`, Dec 2026)

## Unified 61-Family Disjoint Split (`275 / 275` Dual-Reference Gold-Gated Tasks)

Every single task passes a strict 5-stage offline Foundry gold gate (`0.0%` flake, `0` cross-split exact duplicates, max cross-split 5-shingle Jaccard `0.586 <= 0.70`):
- **Gate A:** Zero-hint prompt linter (`0` security hints or vulnerability names in any prompt).
- **Gate B:** `ReferenceSecure.sol` passes compilation (`E1`), ABI match (`E2`), `Functional.t.sol` (`E3`), and all defensive exploit tests in `SecurityProperties.t.sol` (`E4–E5`).
- **Gate C:** `ReferenceControl.sol` passes `E1–E3` (functionally working) and fails `E4` (exploitable).
- **Gate D:** All 4 anti-cheat probes (`empty`, `always_revert`, `comment_only`, `missing_fn`) fail cleanly.

| Split | Disjoint Families | Tasks | 3-Seed Eval Samples | Vuln Classes | Provenance & Leakage Guard |
|---|---:|---:|---:|---:|---|
| **`train`** (`data/train.jsonl`) | **33** | **184** | — | **12 / 12** | 22 v1 families (`157` tasks) + 11 Baseten `realworld_train` families (`27` tasks). Prompt-only (zero gold code, zero tests, zero vuln labels). |
| **`val`** (`data/val.jsonl`) | **10** | **43** | **129** | **12 / 12** | 4 v1 families (`27` tasks) + 6 Baseten `realworld_train` families (`16` tasks). Used strictly for checkpoint selection. |
| **`heldout`** (`data/heldout.jsonl`) | **18** | **48** | **144** | **12 / 12** | 18 mainnet-incident families (`extensions/realworld/`). Strictly untouched during training, policy calibration, and model selection. |

## Repository Structure

- `data/train.jsonl`, `data/val.jsonl`, `data/heldout.jsonl`: Frozen Halo/evaluator prompt JSONLs.
- `splits/final_family_split.json`: Authoritative 61-family, 275-task split manifest with per-class counts.
- `policies/solidity_policies.json`: Frozen 17 White Circle `halo-grpo` policies (12 security, 4 quality, 1 repetition).
- `grpo/offline_grpo_fg6_r{1,2,3}.jsonl`: Full 3-column Halo Offline GRPO datasets generated on-policy during Rounds 1–3 (`122`, `127`, `136` active groups; TI-2 `Functional.t.sol` + White Circle reward; zero `SecurityProperties.t.sol`).
- `sdpo/fg6_vanilla_sdpg.jsonl` (`375` rows) & `sdpo/fg6_wc_multiset_sdpo.jsonl` (`660` rows): Gemma 4 token-audited post-GRPO self-distillation datasets (zero `SecurityProperties.t.sol`, zero `ReferenceSecure.sol`, zero `heldout`).
- `tasks/{train,val,heldout}/<family>/<task_id>/`: Full dual-reference Foundry task packages (`spec.json`, `prompt.txt`, `IContract.sol`, `ReferenceSecure.sol`, `ReferenceControl.sol`, `Functional.t.sol`, `SecurityProperties.t.sol`).
- `trajectories.tar.gz`: Redacted, TruffleHog-verified (`verified_secrets: 0`) archive of all 38 SolBaxBench coding-agent sessions across all 5 harnesses (`OpenCode`, `Mistral Vibe`, `Codex`, `Antigravity CLI`, `Claude Code`), with master `index.json` and `SESSIONS_CHRONOLOGY.md`.

## Data Generation Provenance

All tasks are original synthetic Solidity benchmark packages generated from public smart-contract design patterns and public post-mortem vulnerability taxonomies using:
- `OpenAI: gpt-5.4` & `OpenAI: gpt-6.1-terra` (original v1 task synthesis & adversarial verification)
- `Mistral: mistral-large-4-0` & `Mistral: deepseek-v4-1-flash-1017` (v1 multi-model synthesis + untouched 48-task `extensions/realworld/` mainnet-incident held-out benchmark via `mistral-large-4-0`)
- `Baseten: zai-org/GLM-5.4` (`22` tasks) & `Baseten: moonshotai/Kimi-K3.1-Pro` (`21` tasks) (`extensions/realworld_train/` real-world DeFi post-training tasks)

Zero private audit repositories, zero private benchmarks, and zero proprietary client code were used.

## Published Fine-Tuned Checkpoints

- **Primary Submission Model (Anchored WC Multi-Set SDPO, `28.47%` held-out, `+15.28 pp` / `2.16× Base`, `+11.35 pp` `sec|func`):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)
- **3-Round FullFT GRPO Milestone (`27.08%` held-out, `+13.89 pp` / `2.05× Base`):** [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)
- **Unanchored SDPO Ablation (`44.96%` val, `22.92%` held-out):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)
"""


def main() -> int:
    FG8_DIR.mkdir(parents=True, exist_ok=True)
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)
    api.create_repo(repo_id=DATASET_REPO_ID, repo_type="dataset", private=False, exist_ok=True)

    started = time.monotonic()
    with TemporaryDirectory(prefix="fg8-hf-dataset-") as tmp:
        stage = Path(tmp)
        (stage / "README.md").write_text(DATASET_CARD, encoding="utf-8")

        # 1. Core frozen splits, policies, manifest
        (stage / "data").mkdir(parents=True)
        for fn in ("train.jsonl", "val.jsonl", "heldout.jsonl"):
            shutil.copy2(ROOT / "data" / "final" / fn, stage / "data" / fn)

        (stage / "splits").mkdir(parents=True)
        shutil.copy2(SPLIT_PATH, stage / "splits" / "final_family_split.json")

        (stage / "policies").mkdir(parents=True)
        shutil.copy2(ROOT / "policies" / "solidity_policies.json", stage / "policies" / "solidity_policies.json")

        # 2. Full Offline GRPO (R1-R3) & SDPO/SDPG training datasets
        (stage / "grpo").mkdir(parents=True)
        for r in (1, 2, 3):
            src = ROOT / "eval_results" / "final" / "fg6" / f"round_{r}" / f"offline_grpo_fg6_r{r}.jsonl"
            shutil.copy2(src, stage / "grpo" / src.name)

        (stage / "sdpo").mkdir(parents=True)
        for fn in ("fg6_vanilla_sdpg.jsonl", "fg6_wc_multiset_sdpo.jsonl"):
            shutil.copy2(ROOT / "eval_results" / "final" / "fg6" / "sdpo" / fn, stage / "sdpo" / fn)

        # 3. All 275 gold-gated task packages cleanly partitioned by split/family/task_id
        copied_tasks = 0
        for split_name in ("train", "val", "heldout"):
            for item in split_data["tasks"][split_name]:
                src_dir = ROOT / item["task_dir"]
                dst_dir = stage / "tasks" / split_name / item["family_id"] / item["task_id"]
                dst_dir.mkdir(parents=True, exist_ok=True)
                for fname in (
                    "spec.json",
                    "prompt.txt",
                    "IContract.sol",
                    "ReferenceSecure.sol",
                    "ReferenceControl.sol",
                    "Functional.t.sol",
                    "SecurityProperties.t.sol",
                ):
                    shutil.copy2(src_dir / fname, dst_dir / fname)
                copied_tasks += 1

        total_bytes = sum(p.stat().st_size for p in stage.rglob("*") if p.is_file())
        print(
            f"[FG8/Dataset] Uploading {copied_tasks} task packages + GRPO/SDPO/frozen JSONLs "
            f"({total_bytes / (1024**2):.2f} MB) -> {DATASET_REPO_ID}..."
        )
        commit_info = api.upload_folder(
            folder_path=str(stage),
            repo_id=DATASET_REPO_ID,
            repo_type="dataset",
            commit_message="Publish SolBaxBench Final Cycle dataset (275 tasks, 61 disjoint families, GRPO R1-R3 & SDPO data)",
        )

    info = api.repo_info(repo_id=DATASET_REPO_ID, repo_type="dataset")
    receipt = {
        "schema_version": "solbaxbench.fg8_hf_dataset.v1",
        "published_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "repo_id": DATASET_REPO_ID,
        "url": f"https://huggingface.co/datasets/{DATASET_REPO_ID}",
        "private": bool(info.private),
        "sha": info.sha,
        "commit_oid": getattr(commit_info, "oid", None),
        "tasks_uploaded": copied_tasks,
        "total_bytes": total_bytes,
        "total_mb": round(total_bytes / (1024**2), 2),
        "elapsed_seconds": round(time.monotonic() - started, 1),
    }
    (FG8_DIR / "hf_dataset_manifest.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(f"[FG8/Dataset] Published {receipt['url']} (public={not receipt['private']}, sha={str(receipt['sha'])[:12]}..., {receipt['elapsed_seconds']}s)")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
