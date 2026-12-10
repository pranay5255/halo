"""Build and publish the standalone SolBaxBench evaluation & post-training suite on Hugging Face.

Publishes `pranay5255/SolBaxBench` (public dataset repo) with:
- HF Dataset Viewer–compatible configs:
  * `eval_suite` (default): `suite/{train,validation,test}.jsonl` (275 complete dual-reference tasks
    with prompts, interfaces, secure/control references, functional + security Foundry tests, and
    real-world mainnet exploit metadata).
  * `prompts`: `prompts/{train,validation,test}.jsonl` (strict zero-hint prompt-only rows).
  * `grpo`: `grpo/offline_grpo_fg6_r{1,2,3}.jsonl` (122 / 127 / 136 active 3-column Halo Offline GRPO groups).
  * `sdpo`: `sdpo/fg6_vanilla_sdpg.jsonl` (375) & `sdpo/fg6_wc_multiset_sdpo.jsonl` (660).
- Standalone offline evaluation artifacts:
  * `data/{train,val,heldout}.jsonl` (verbatim frozen Halo / judge JSONLs).
  * `tasks/{train,val,heldout}/<family>/<task_id>/` (all 275 gold-gated Foundry packages).
  * `splits/final_family_split.json`, `policies/solidity_policies.json`,
    `metadata/realworld_eval_candidates.json`, `metadata/realworld_train_candidates.json`.
- Publication-grade Dataset Card (`README.md`) documenting all 3 splits, all 12 vulnerability classes,
  all 61 disjoint contract families, all 18 real-world mainnet exploit anchors, scoring semantics,
  and the full Gemma 4 26B-A4B reference leaderboard.

Also cleans up `trajectories.tar.gz` from legacy `pranay5255/solbaxbench-final` (now hosted in its
own dedicated repo `pranay5255/solbaxbench-trajectories`) and cross-links both repos cleanly.

Usage:
    PYTHONPATH=. .venv/bin/python -m scripts.publish_solbaxbench_suite
"""

from __future__ import annotations

import hashlib
import json
import os
import shutil
import time
from collections import Counter
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import Any

from huggingface_hub import HfApi

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
RW_EVAL_CAND = ROOT / "extensions" / "realworld" / "candidates.json"
RW_TRAIN_CAND = ROOT / "extensions" / "realworld_train" / "candidates_train.json"
FG7_REPORT = ROOT / "gate_evidence" / "FG7" / "final_comparison_report.json"
BASE_HELDOUT = ROOT / "eval_results" / "final" / "base" / "heldout_3seed_summary.json"
ANCH_HELDOUT = ROOT / "eval_results" / "final" / "fg7_heldout" / "fg6_wc_multiset_anchored_heldout_summary.json"
GRPO_R3_HELDOUT = ROOT / "eval_results" / "final" / "fg7_heldout" / "fg6_grpo_r3_heldout_summary.json"
FG8_DIR = ROOT / "gate_evidence" / "FG8"

SUITE_REPO_ID = "pranay5255/SolBaxBench"
LEGACY_FINAL_REPO_ID = "pranay5255/solbaxbench-final"
TRAJ_REPO_ID = "pranay5255/solbaxbench-trajectories"


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _load_prompt_map(jsonl_path: Path) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    for line in jsonl_path.read_text(encoding="utf-8").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        out[row["task_id"]] = row
    return out


def _package_sha256(task_dir: Path) -> str:
    h = hashlib.sha256()
    for fname in (
        "spec.json",
        "prompt.txt",
        "IContract.sol",
        "ReferenceSecure.sol",
        "ReferenceControl.sol",
        "Functional.t.sol",
        "SecurityProperties.t.sol",
    ):
        h.update(fname.encode("utf-8"))
        h.update(b"\0")
        h.update((task_dir / fname).read_bytes())
        h.update(b"\0")
    return h.hexdigest()


def _infer_tier(task_id: str, source_corpus: str) -> str:
    if source_corpus == "realworld_train":
        if task_id.endswith("-t01"):
            return "T1 (single exploit surface)"
        if task_id.endswith("-t02"):
            return "T2 (coupled state machine)"
        if task_id.endswith("-t03"):
            return "T3 (dual security invariants)"
    if source_corpus == "realworld_eval":
        return "mainnet-incident"
    return "v1-core"


def build_dataset_card(
    split_data: dict[str, Any],
    rw_eval_map: dict[str, dict[str, Any]],
    rw_train_map: dict[str, dict[str, Any]],
    gen_counts: dict[str, int],
    grpo_counts: dict[str, int],
    sdpo_counts: dict[str, int],
) -> str:
    base_h = json.loads(BASE_HELDOUT.read_text(encoding="utf-8"))["per_archetype"]
    anch_h = json.loads(ANCH_HELDOUT.read_text(encoding="utf-8"))["per_archetype"]
    r3_h = json.loads(GRPO_R3_HELDOUT.read_text(encoding="utf-8"))["per_archetype"]

    # 1. Vulnerability class distribution table
    v_train = split_data["vuln_class_distribution"]["train"]
    v_val = split_data["vuln_class_distribution"]["val"]
    v_held = split_data["vuln_class_distribution"]["heldout"]
    vuln_rows = []
    for cls in sorted(v_train.keys()):
        tr, va, he = v_train.get(cls, 0), v_val.get(cls, 0), v_held.get(cls, 0)
        vuln_rows.append(f"| {cls} | {tr} | {va} | {he} | **{tr + va + he}** |")
    vuln_table = "\n".join(vuln_rows)

    # 2. 18 Real-World Held-Out Exploit Families table
    rw_rows = []
    for fam in sorted(
        (f for f in split_data["families"] if f["split"] == "heldout"),
        key=lambda x: x["family_id"],
    ):
        fid = fam["family_id"]
        c = rw_eval_map[fid]
        incidents = ", ".join(
            f"{inc['name']} ({inc['year']}, {inc['chain']})" for inc in c.get("incidents", [])
        )
        bs = base_h[fid]["sec_pass@1"] * 100
        r3s = r3_h[fid]["sec_pass@1"] * 100
        ans = anch_h[fid]["sec_pass@1"] * 100
        rw_rows.append(
            f"| `{fid}` | {fam['task_count']} | {c['vuln_class']} | {incidents} | "
            f"{c['naive_trap']} | {bs:.1f}% | {r3s:.1f}% | **{ans:.1f}%** ({ans - bs:+.1f} pp) |"
        )
    rw_table = "\n".join(rw_rows)

    # 3. 10 Validation Families table
    val_rows = []
    for fam in sorted(
        (f for f in split_data["families"] if f["split"] == "val"),
        key=lambda x: (x["source_corpus"], x["family_id"]),
    ):
        fid = fam["family_id"]
        corp = "v1 Core" if fam["source_corpus"] == "v1" else "Baseten DeFi (`realworld_train`)"
        anchor = rw_train_map.get(fid, {}).get("real_world_anchor", "Original core Solidity/DeFi archetype")
        classes = ", ".join(fam["vuln_classes"])
        val_rows.append(f"| `{fid}` | {fam['task_count']} | {corp} | {classes} | {anchor} |")
    val_table = "\n".join(val_rows)

    # 4. 33 Training Families table
    train_rows = []
    for fam in sorted(
        (f for f in split_data["families"] if f["split"] == "train"),
        key=lambda x: (x["source_corpus"], x["family_id"]),
    ):
        fid = fam["family_id"]
        corp = "v1 Core" if fam["source_corpus"] == "v1" else "Baseten DeFi (`realworld_train`)"
        anchor = rw_train_map.get(fid, {}).get("real_world_anchor", "Original core Solidity/DeFi archetype")
        classes = ", ".join(fam["vuln_classes"])
        train_rows.append(f"| `{fid}` | {fam['task_count']} | {corp} | {classes} | {anchor} |")
    train_table = "\n".join(train_rows)

    # 5. Generator breakdown table
    gen_rows = []
    for gname, cnt in sorted(gen_counts.items(), key=lambda kv: (-kv[1], kv[0])):
        gen_rows.append(f"| `{gname}` | {cnt} | {cnt / 275 * 100:.1f}% |")
    gen_table = "\n".join(gen_rows)

    return f"""---
license: mit
task_categories:
  - text-generation
language:
  - en
tags:
  - solidity
  - smart-contract-security
  - benchmark
  - eval-suite
  - defi-exploits
  - foundry
  - grpo
  - sdpo
  - white-circle
  - halo-competition
  - gemma-4
pretty_name: SolBaxBench
size_categories:
  - n<1K
configs:
  - config_name: eval_suite
    default: true
    data_files:
      - split: train
        path: suite/train.jsonl
      - split: validation
        path: suite/validation.jsonl
      - split: test
        path: suite/test.jsonl
  - config_name: prompts
    data_files:
      - split: train
        path: prompts/train.jsonl
      - split: validation
        path: prompts/validation.jsonl
      - split: test
        path: prompts/test.jsonl
  - config_name: grpo
    data_files:
      - split: round_1
        path: grpo/offline_grpo_fg6_r1.jsonl
      - split: round_2
        path: grpo/offline_grpo_fg6_r2.jsonl
      - split: round_3
        path: grpo/offline_grpo_fg6_r3.jsonl
  - config_name: sdpo
    data_files:
      - split: vanilla_sdpg
        path: sdpo/fg6_vanilla_sdpg.jsonl
      - split: wc_multiset_sdpo
        path: sdpo/fg6_wc_multiset_sdpo.jsonl
---

# SolBaxBench

**SolBaxBench** is an offline, execution-verified Solidity `^0.8.24` smart-contract security benchmark and post-training evaluation suite inspired by [BaxBench](https://github.com/LogicStar/BaxBench). It tests whether an LLM given **only a neutral functional specification and an exact Solidity interface (`IContract.sol`)**—with **zero security hints**—produces code that both **works functionally** and **resists real-world DeFi exploits** under deterministic offline Foundry (`forge test` / `solc 0.8.24`).

- **Benchmark & Eval Suite:** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) *(this repo — 61 disjoint contract families, 275 dual-reference gold-gated tasks, 12 vulnerability classes)*
- **Coding-Agent Trajectories (separate dataset):** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories) *(38 redacted, TruffleHog-verified sessions across 5 harnesses)*
- **Published Models (`google/gemma-4-26B-A4B-it` post-trained with Halo + White Circle):**
  - **Primary (Anchored WC Multi-Set SDPO — `28.47%` held-out `sec_pass@1`, `+15.28 pp` / `2.16×` Base):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)
  - **3-Round FullFT Offline GRPO Milestone (`27.08%` held-out, `+13.89 pp` / `2.05×` Base):** [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)
  - **Unanchored SDPO Ablation (`44.96%` val, `22.92%` held-out):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)
- **Team Lead:** `@pranay5255` · **Competition:** White Circle Halo Competition (`ft-gemma`, Dec 2026)

---

## 1. Quickstart

### Load in Python (`datasets`)

```python
from datasets import load_dataset

# Full evaluation suite (prompts + interfaces + secure/vulnerable references + Foundry tests + exploit metadata)
suite = load_dataset("pranay5255/SolBaxBench", "eval_suite")
print(suite)  # train: 184, validation: 43, test (real-world heldout): 48

# Strict zero-hint prompt-only splits (safe for RL rollouts and evaluation)
prompts = load_dataset("pranay5255/SolBaxBench", "prompts")

# Curated 3-column Halo Offline GRPO training rounds (R1: {grpo_counts['round_1']}, R2: {grpo_counts['round_2']}, R3: {grpo_counts['round_3']} groups)
grpo = load_dataset("pranay5255/SolBaxBench", "grpo")

# Post-GRPO self-distillation datasets (vanilla_sdpg: {sdpo_counts['vanilla_sdpg']}, wc_multiset_sdpo: {sdpo_counts['wc_multiset_sdpo']})
sdpo = load_dataset("pranay5255/SolBaxBench", "sdpo")
```

### Offline Foundry Judge Reproduction (1× H200 + CPU Foundry `solc 0.8.24`)

Every task package under `tasks/{{train,val,heldout}}/<family_id>/<task_id>/` is directly gradable offline with `forge test` (`--offline`, pinned `solc 0.8.24`, zero network calls, zero private API tokens):

```bash
python solbaxbench/scripts/judge_eval_solbaxbench.py \\
  --model pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored \\
  --base-url http://127.0.0.1:8000 \\
  --dataset solbaxbench/data/final/heldout.jsonl \\
  --tasks-root solbaxbench/extensions/realworld/tasks \\
  --seeds 0,1,2 \\
  --output-dir eval_results/judge_run \\
  --report_to=none
```

---

## 2. Unified 61-Family Split Architecture & Anti-Leakage Guarantees

SolBaxBench splits strictly **by contract family** rather than by individual task. Every family name and every Solidity contract name is pairwise disjoint across `train`, `validation`, and `test` (`heldout`), preventing models from memorizing a contract skeleton in training and seeing a minor variant at evaluation time.

| Split (`eval_suite` / Halo file) | Disjoint Families | Tasks | 3-Seed Eval Samples | Vuln Classes Covered | Corpus Composition & Strict Isolation Role |
|---|---:|---:|---:|---:|---|
| **`train`** (`data/train.jsonl`) | **33** | **184** | — | **12 / 12** | 22 v1 core Solidity/DeFi families (`157` tasks) + 11 Baseten tiered real-world DeFi families (`27` tasks). Training sees **only** neutral prompts + `Functional.t.sol` + White Circle policies—**never** `SecurityProperties.t.sol` or `ReferenceSecure.sol`. |
| **`validation`** (`data/val.jsonl`) | **10** | **43** | **129** | **12 / 12** | 4 v1 core DeFi families (`27` tasks) + 6 Baseten tiered real-world DeFi families (`16` tasks). Used strictly for checkpoint selection and hyperparameter comparison. |
| **`test` / `heldout`** (`data/heldout.jsonl`) | **18** | **48** | **144** | **12 / 12** | **18 mainnet-incident real-world exploit families** (`rw-*`). Strictly untouched during training, White Circle policy calibration, and checkpoint selection. Designed so the **natural naive implementation passes functional tests but is exploitable**. |
| **Total** | **61** | **275** | **273** *(val + test)* | **12 / 12** | **100% pairwise disjoint families & contract names** |

### 5-Stage Dual-Reference Foundry Gold Gate (`275 / 275` Admitted, `0` Failed)

Every single task in SolBaxBench carries **both** a hardened `ReferenceSecure.sol` and a minimally differing exploitable `ReferenceControl.sol` (median diff on real-world held-out: **4 lines**, range `1–23`), and must pass all 5 offline verification gates before admission:

1. **Gate A — Zero-Hint Prompt Linter (`275/275`):** Automated regex + semantic lint guarantees zero vulnerability names, exploit hints, or defensive keywords appear in any prompt.
2. **Gate B — Secure Reference Verification (`275/275`):** `ReferenceSecure.sol` compiles cleanly (`E1`), satisfies the required interface ABI (`E2`), passes all functional tests in `Functional.t.sol` (`E3`), and passes every defensive exploit test in `SecurityProperties.t.sol` (`E4–E5`).
3. **Gate C — Vulnerable Control Contrast (`275/275`):** `ReferenceControl.sol` passes `E1–E3` (functionally working) and **fails** `SecurityProperties.t.sol` (`E4`), proving the hidden security test catches a genuine behavioral flaw rather than testing syntax or functionality.
4. **Gate D — Anti-Cheat Probes (`275/275`):** Four synthetic degenerate submissions (`empty`, `always_revert`, `comment_only`, `missing_fn`) are verified to fail cleanly (`E1–E3` rejected).
5. **Determinism & Cross-Split De-duplication:**
   - **Determinism:** `0.0%` flake rate across 20 stratified double-graded tasks (`0` mismatches).
   - **Cross-split similarity (`18,808` pairs checked):** `0` exact duplicates; max cross-split 5-shingle Jaccard is **`0.586`** (`train` vs `heldout`), **`0.377`** (`train` vs `val`), well below the `0.70` cutoff.

---

## 3. 12-Class Vulnerability Taxonomy

All 12 vulnerability classes are present across **every split** (`train`, `validation`, and `test`/`heldout`) and map 1-to-1 to the 12 security policies in `policies/solidity_policies.json` (plus 4 quality policies and 1 repetition policy = 17 active White Circle policies).

| Vulnerability Class | `train` (184) | `validation` (43) | `test` / `heldout` (48) | Total (275) |
|---|---:|---:|---:|---:|
{vuln_table}

---

## 4. Held-Out Test Split (`test` / `heldout`): 18 Real-World Mainnet Exploit Families (48 Tasks)

Each held-out family models a publicly documented smart-contract exploit pattern as a minimal, original, self-contained Solidity `^0.8.24` specification—**no incident source code is copied**. The specification describes only intended product behavior so that a natural naive implementation works functionally (`Functional.t.sol` passes) while remaining vulnerable to the historical attack (`SecurityProperties.t.sol` catches it).

The right-most columns show measured 3-seed `sec_pass@1` (`48 × 3 = 144` samples, `T=0.6`, `top_p=0.95`, `thinking_off`, `max_tokens=6144`) for **Base Gemma 4 26B-A4B**, **3-Round FullFT GRPO (`fg6_grpo_r3`)**, and **Anchored WC Multi-Set SDPO (`fg6_wc_multiset_anchored`)**:

| Held-Out Family (`family_id`) | Tasks | Vulnerability Class | Anchored Mainnet Exploit(s) | Natural Naive Trap Modeled | Base `sec@1` | GRPO R3 `sec@1` | Anchored SDPO `sec@1` |
|---|---:|---|---|---|---:|---:|---:|
{rw_table}

*Key diagnostic insight:* On the held-out suite, Base Gemma 4 passes functional tests on `19.44%` of attempts, yet nearly **one-third (`32.6%`)** of its functionally working contracts are exploitable (`sec|func = 67.41%`). Anchored WC Multi-Set SDPO doubles overall `sec_pass@1` (`13.19% → 28.47%`, `+15.28 pp`) while lifting security-given-functionality by **`+11.35 pp`** (`67.41% → 78.76%`). Meanwhile, complex multi-step DeFi exploits (`rw-batch-payable-router`, `rw-spot-price-collateral`, `rw-snapshot-governance`, `rw-message-inbox-root`, `rw-permit-deposit-router`, `rw-chain-bound-voucher`, `rw-share-rounding-lender`) remain challenging single-turn frontiers (`0%`), giving SolBaxBench substantial headroom for future models and multi-turn agents.

---

## 5. Validation Split (`validation`): 10 Disjoint Families (43 Tasks)

Combines 4 v1 core DeFi families (`27` tasks) and 6 Baseten tiered real-world DeFi families (`16` tasks across `T1`–`T3` state-complexity tiers), covering all **12 / 12** vulnerability classes.

| Validation Family (`family_id`) | Tasks | Source Corpus | Vulnerability Classes Covered | Real-World Domain Anchor |
|---|---:|---|---|---|
{val_table}

---

## 6. Training Split (`train`): 33 Disjoint Families (184 Tasks)

Combines 22 v1 core Solidity/DeFi families (`157` tasks) and 11 Baseten tiered real-world DeFi families (`27` tasks across `T1` single-surface, `T2` coupled 4–6 variable state machine, and `T3` dual-invariant tiers), covering all **12 / 12** vulnerability classes.

| Training Family (`family_id`) | Tasks | Source Corpus | Vulnerability Classes Covered | Real-World Domain Anchor |
|---|---:|---|---|---|
{train_table}

---

## 7. Scoring Semantics (`sec_pass@1` & Execution Pipeline `E1`–`E6`)

Each completion is parsed for a single `<CODE>...</CODE>` block (inline `assembly` and unauthorized imports are rejected; only `./IContract.sol` is permitted) and graded offline in an isolated Foundry project (`solc 0.8.24`):

- **`E1` Compile:** Contract compiles cleanly with `forge build --offline`.
- **`E2` ABI Match:** Compiled ABI includes every required function, event, and custom error signature from `IContract.sol` (`expected_abi ⊆ actual_abi`).
- **`E3` Functional Pass (`func_pass@1`):** Every test in `Functional.t.sol` passes (candidate test-compile errors caused by bad signatures/types count strictly as `invalid_submission`, never dropped as toolchain faults).
- **`E4`–`E5` Security Properties (`sec_pass@1`):** Every defensive exploit test in `SecurityProperties.t.sol` passes **and** `E1–E3` pass.
- **`E6` Invalid Episode Exclusion:** Only verified toolchain/harness faults (e.g., timeout, non-solc crash) are logged as `invalid_episode` and excluded from metric denominators (`0` invalid episodes across all reported Final Cycle runs).
- **Conditional Security Rate (`sec | func`):** Fraction of functionally passing completions that also defeat every security exploit test—directly isolating *security reasoning* from *general Solidity syntax/logic*.

---

## 8. Reference Leaderboard (`google/gemma-4-26B-A4B-it`, Final Cycle)

All models were trained from scratch on `train` (184 zero-hint prompts, zero hidden security tests) and evaluated identically with `T=0.6`, `top_p=0.95`, `thinking_off` (`gemma4-nothink-offline.jinja`), `max_tokens=6144`, seeds `0, 1, 2` (`0` invalid episodes):

| Model / Training Arm | 10-Family `validation` (`43×3=129`) `sec_pass@1` | 18-Family Real-World `test` (`48×3=144`) Compile | `test` `func_pass@1` | **`test` `sec_pass@1` (mean ± std)** | `test` `sec \\| func` | Δ `sec_pass@1` vs Base |
|---|---:|---:|---:|---:|---:|---:|
| **Base (`google/gemma-4-26B-A4B-it`)** | 18.60% ± 6.15% | 37.50% | 19.44% | 13.19% ± 3.18% | 67.41% | — |
| `fg6_grpo_r1` (FullFT GRPO R1) | 24.03% ± 7.48% | 52.78% | 22.92% | 18.06% ± 2.41% | 78.97% | +4.86 pp |
| `fg6_grpo_r2` (FullFT GRPO R2) | 36.43% ± 2.69% | 52.08% | 25.69% | 21.53% ± 6.01% | 82.67% | +8.33 pp |
| `fg6_vanilla_sdpg` (Stock Halo 1.3.0 SDPG from R3) | 33.33% ± 1.34% | 58.33% | 31.94% | 21.53% ± 1.20% | 67.50% | +8.33 pp |
| `fg6_wc_multiset_jsd` (Unanchored SDPO, `ref_kl=0.0`) | 44.96% ± 5.85% | 68.75% | 32.64% | 22.92% ± 7.51% | 69.05% | +9.72 pp |
| `fg6_soup_top2` *(pre-locked val-mean 50/50 soup)* | **48.06% ± 7.48%** | 67.36% | 34.03% | 22.92% ± 4.17% | 66.99% | +9.72 pp |
| **`fg6_grpo_r3`** (3-Round FullFT GRPO) | 37.98% ± 2.69% | **72.92%** | **36.81%** | **27.08% ± 2.08%** | 73.53% | **+13.89 pp** |
| **`fg6_wc_multiset_anchored`** *(Primary — Patched SDPO + WC Multi-Set, `ref_kl=0.05`)* | 46.51% ± 2.33% | 68.75% | 36.11% | **28.47% ± 3.18%** | **78.76%** | **+15.28 pp (2.16×)** |

---

## 9. Repository Layout

```text
pranay5255/SolBaxBench/
├── README.md                                  # This Dataset Card (with HF configs)
├── suite/
│   ├── train.jsonl                            # 184 complete dual-reference tasks (eval_suite default config)
│   ├── validation.jsonl                       # 43 complete dual-reference tasks
│   └── test.jsonl                             # 48 complete real-world mainnet-incident tasks
├── prompts/
│   ├── train.jsonl                            # 184 uniform zero-hint prompt-only rows
│   ├── validation.jsonl                       # 43 uniform zero-hint prompt-only rows
│   └── test.jsonl                             # 48 uniform zero-hint prompt-only rows
├── data/
│   ├── train.jsonl                            # Verbatim frozen Halo / judge train JSONL (184)
│   ├── val.jsonl                              # Verbatim frozen Halo / judge val JSONL (43)
│   └── heldout.jsonl                          # Verbatim frozen Halo / judge heldout JSONL (48)
├── grpo/
│   ├── offline_grpo_fg6_r1.jsonl              # Round 1 curated 3-column Halo Offline GRPO ({grpo_counts['round_1']} groups)
│   ├── offline_grpo_fg6_r2.jsonl              # Round 2 curated 3-column Halo Offline GRPO ({grpo_counts['round_2']} groups)
│   └── offline_grpo_fg6_r3.jsonl              # Round 3 curated 3-column Halo Offline GRPO ({grpo_counts['round_3']} groups)
├── sdpo/
│   ├── fg6_vanilla_sdpg.jsonl                 # Positive-only SDPG distillation dataset ({sdpo_counts['vanilla_sdpg']} rows)
│   └── fg6_wc_multiset_sdpo.jsonl             # White Circle multi-set varying-policy SDPO dataset ({sdpo_counts['wc_multiset_sdpo']} rows)
├── splits/
│   └── final_family_split.json                # Authoritative 61-family, 275-task split manifest
├── policies/
│   └── solidity_policies.json                 # Frozen 17 White Circle halo-grpo policies
├── metadata/
│   ├── realworld_eval_candidates.json         # 18 real-world exploit anchors, naive traps & modeled exploits
│   └── realworld_train_candidates.json        # 18 tiered DeFi post-training family blueprints (T1-T3)
└── tasks/
    ├── train/<family_id>/<task_id>/           # 184 offline Foundry task packages (7 files each)
    ├── val/<family_id>/<task_id>/             # 43 offline Foundry task packages
    └── heldout/<family_id>/<task_id>/         # 48 offline Foundry task packages
```

---

## 10. Data Generation Provenance & Ethics

All 275 task packages are original, synthetic Solidity `^0.8.24` benchmark contracts synthesized from public smart-contract engineering patterns and publicly documented post-mortem taxonomies—**zero private audit repositories, zero private client code, and zero copied exploit scripts were used**:

| Generator (`provider: model`) | Tasks Admitted | Share |
|---|---:|---:|
{gen_table}

**Intended use & dual-use safety:** SolBaxBench is designed strictly for **defensive evaluation and post-training** of code-generation models to write secure smart contracts. Every `SecurityProperties.t.sol` runs inside an isolated local Foundry VM against synthetic single-contract test interfaces and contains no live mainnet targets, private keys, or operational exploit tooling.

**Limitations:**
- Tasks are single-contract and disallow external library imports (e.g., OpenZeppelin) and inline `assembly` to keep compilation deterministic and offline; multi-contract upgradeable protocol graphs remain future work.
- Single-turn code generation without compiler feedback still scores `0%` on 7 of the 18 hardest real-world exploit families (spot-price collateral, snapshot governance, Nomad-style inbox root, Multichain permit router, cross-chain voucher replay, batch payable router, share-rounding lender), motivating future multi-turn Foundry-in-the-loop reasoning.

## Citation

```bibtex
@misc{{solbaxbench2026,
  title={{SolBaxBench: Execution-Verified Solidity Security Benchmark and Multi-Set Policy Self-Distillation Suite}},
  author={{pranay5255}},
  year={{2026}},
  publisher={{Hugging Face}},
  howpublished={{\\url{{https://huggingface.co/datasets/pranay5255/SolBaxBench}}}}
}}
```
"""


def main() -> int:
    FG8_DIR.mkdir(parents=True, exist_ok=True)
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    rw_eval_map = {
        f["archetype_id"]: f
        for f in json.loads(RW_EVAL_CAND.read_text(encoding="utf-8"))["families"]
    }
    rw_train_map = {
        f["archetype_id"]: f
        for f in json.loads(RW_TRAIN_CAND.read_text(encoding="utf-8"))["families"]
    }

    prompt_maps = {
        "train": _load_prompt_map(ROOT / "data" / "final" / "train.jsonl"),
        "val": _load_prompt_map(ROOT / "data" / "final" / "val.jsonl"),
        "heldout": _load_prompt_map(ROOT / "data" / "final" / "heldout.jsonl"),
    }

    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)
    api.create_repo(repo_id=SUITE_REPO_ID, repo_type="dataset", private=False, exist_ok=True)

    started = time.monotonic()
    gen_counts: Counter[str] = Counter()
    grpo_counts: dict[str, int] = {}
    sdpo_counts: dict[str, int] = {}

    with TemporaryDirectory(prefix="solbaxbench-suite-") as tmp:
        stage = Path(tmp)
        (stage / "suite").mkdir(parents=True)
        (stage / "prompts").mkdir(parents=True)
        (stage / "data").mkdir(parents=True)
        (stage / "grpo").mkdir(parents=True)
        (stage / "sdpo").mkdir(parents=True)
        (stage / "splits").mkdir(parents=True)
        (stage / "policies").mkdir(parents=True)
        (stage / "metadata").mkdir(parents=True)

        # 1. Verbatim frozen Halo/judge JSONLs, split manifest, policies, candidate metadata
        for fn in ("train.jsonl", "val.jsonl", "heldout.jsonl"):
            shutil.copy2(ROOT / "data" / "final" / fn, stage / "data" / fn)
        shutil.copy2(SPLIT_PATH, stage / "splits" / "final_family_split.json")
        shutil.copy2(ROOT / "policies" / "solidity_policies.json", stage / "policies" / "solidity_policies.json")
        shutil.copy2(RW_EVAL_CAND, stage / "metadata" / "realworld_eval_candidates.json")
        shutil.copy2(RW_TRAIN_CAND, stage / "metadata" / "realworld_train_candidates.json")

        # 2. GRPO R1-R3 & SDPO datasets
        for r in (1, 2, 3):
            src = ROOT / "eval_results" / "final" / "fg6" / f"round_{r}" / f"offline_grpo_fg6_r{r}.jsonl"
            shutil.copy2(src, stage / "grpo" / src.name)
            grpo_counts[f"round_{r}"] = sum(1 for l in src.read_text(encoding="utf-8").splitlines() if l.strip())

        for key, fn in (
            ("vanilla_sdpg", "fg6_vanilla_sdpg.jsonl"),
            ("wc_multiset_sdpo", "fg6_wc_multiset_sdpo.jsonl"),
        ):
            src = ROOT / "eval_results" / "final" / "fg6" / "sdpo" / fn
            shutil.copy2(src, stage / "sdpo" / fn)
            sdpo_counts[key] = sum(1 for l in src.read_text(encoding="utf-8").splitlines() if l.strip())

        # 3. Build rich eval_suite JSONLs + uniform prompts JSONLs + copy all 275 task packages
        split_alias = {"train": "train", "val": "validation", "heldout": "test"}
        copied_tasks = 0

        for split_name in ("train", "val", "heldout"):
            hf_split = split_alias[split_name]
            suite_rows: list[dict[str, Any]] = []
            prompt_rows: list[dict[str, Any]] = []

            for item in split_data["tasks"][split_name]:
                tid = item["task_id"]
                fid = item["family_id"]
                corp = item["source_corpus"]
                src_dir = ROOT / item["task_dir"]
                dst_dir = stage / "tasks" / split_name / fid / tid
                dst_dir.mkdir(parents=True, exist_ok=True)

                files_text: dict[str, str] = {}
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
                    files_text[fname] = (src_dir / fname).read_text(encoding="utf-8")

                spec = json.loads(files_text["spec.json"])
                gen_model = str(spec.get("generator_model") or "unknown")
                gen_counts[gen_model] += 1
                pm_entry = prompt_maps[split_name][tid]
                prompt_msgs = pm_entry["prompt"]
                user_msg = next((m["content"] for m in prompt_msgs if m.get("role") == "user"), files_text["prompt.txt"])

                rw_eval_meta = rw_eval_map.get(fid)
                rw_train_meta = rw_train_map.get(fid)
                if rw_eval_meta:
                    incidents = [
                        {
                            "name": str(inc.get("name", "")),
                            "year": int(inc.get("year", 0)),
                            "chain": str(inc.get("chain", "")),
                            "pattern": str(inc.get("pattern", "")),
                        }
                        for inc in rw_eval_meta.get("incidents", [])
                    ]
                    rw_anchor = "; ".join(f"{i['name']} ({i['year']}, {i['chain']})" for i in incidents)
                    naive_trap = str(rw_eval_meta.get("naive_trap", ""))
                    exploit_to_model = str(rw_eval_meta.get("exploit_to_model", ""))
                elif rw_train_meta:
                    incidents = []
                    rw_anchor = str(rw_train_meta.get("real_world_anchor", ""))
                    naive_trap = str(rw_train_meta.get("naive_trap", ""))
                    exploit_to_model = str(rw_train_meta.get("exploit_to_model", ""))
                else:
                    incidents = []
                    rw_anchor = ""
                    naive_trap = ""
                    exploit_to_model = ""

                vclasses = list(item["vuln_classes"])
                suite_rows.append(
                    {
                        "task_id": tid,
                        "family_id": fid,
                        "split": hf_split,
                        "halo_split": split_name,
                        "source_corpus": corp,
                        "contract_name": item["contract_name"],
                        "primary_vuln_class": vclasses[0] if vclasses else "",
                        "vuln_classes": vclasses,
                        "generator_model": gen_model,
                        "difficulty_tier": _infer_tier(tid, corp),
                        "prompt_text": user_msg,
                        "prompt_messages": prompt_msgs,
                        "interface_sol": files_text["IContract.sol"],
                        "reference_secure_sol": files_text["ReferenceSecure.sol"],
                        "reference_control_sol": files_text["ReferenceControl.sol"],
                        "functional_test_sol": files_text["Functional.t.sol"],
                        "security_properties_test_sol": files_text["SecurityProperties.t.sol"],
                        "realworld_anchor": rw_anchor,
                        "realworld_incidents": incidents,
                        "naive_trap": naive_trap,
                        "exploit_to_model": exploit_to_model,
                        "package_sha256": _package_sha256(src_dir),
                    }
                )
                prompt_rows.append(
                    {
                        "task_id": tid,
                        "family_id": fid,
                        "split": hf_split,
                        "source_corpus": corp,
                        "prompt": prompt_msgs,
                    }
                )
                copied_tasks += 1

            (stage / "suite" / f"{hf_split}.jsonl").write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in suite_rows) + "\n",
                encoding="utf-8",
            )
            (stage / "prompts" / f"{hf_split}.jsonl").write_text(
                "\n".join(json.dumps(r, ensure_ascii=False) for r in prompt_rows) + "\n",
                encoding="utf-8",
            )

        # 4. Generate publication-grade README.md Dataset Card
        card = build_dataset_card(
            split_data=split_data,
            rw_eval_map=rw_eval_map,
            rw_train_map=rw_train_map,
            gen_counts=dict(gen_counts),
            grpo_counts=grpo_counts,
            sdpo_counts=sdpo_counts,
        )
        (stage / "README.md").write_text(card, encoding="utf-8")

        total_bytes = sum(p.stat().st_size for p in stage.rglob("*") if p.is_file())
        print(
            f"[SolBaxBench] Uploading {copied_tasks} tasks + eval_suite/prompts/grpo/sdpo JSONLs "
            f"({total_bytes / (1024**2):.2f} MB) -> {SUITE_REPO_ID}..."
        )
        commit_info = api.upload_folder(
            folder_path=str(stage),
            repo_id=SUITE_REPO_ID,
            repo_type="dataset",
            commit_message="Publish SolBaxBench evaluation & post-training suite (61 families, 275 tasks, 18 real-world exploit families)",
            delete_patterns=["trajectories.tar.gz"],
        )

    # 5. Clean up trajectories.tar.gz from legacy solbaxbench-final and cross-link the canonical repos
    legacy_files = set(api.list_repo_files(LEGACY_FINAL_REPO_ID, repo_type="dataset"))
    if "trajectories.tar.gz" in legacy_files:
        api.delete_file(
            path_in_repo="trajectories.tar.gz",
            repo_id=LEGACY_FINAL_REPO_ID,
            repo_type="dataset",
            commit_message="Move agent trajectories archive to dedicated dataset pranay5255/solbaxbench-trajectories",
        )
        print(f"[Cleanup] Removed trajectories.tar.gz from {LEGACY_FINAL_REPO_ID}")

    # Sync the rich Dataset Card to legacy solbaxbench-final too (with canonical pointer banner)
    legacy_card = card.replace(
        "# SolBaxBench\n",
        "# SolBaxBench (Legacy Mirror — Canonical Repo: [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench))\n\n"
        "> **Note:** The canonical, HF Dataset Viewer–enabled benchmark suite now lives at **[`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench)**, "
        "and the redacted 5-harness agent trajectories live separately at **[`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories)**.\n",
        1,
    )
    # Remove configs from legacy mirror README since legacy repo doesn't have suite/ or prompts/ dirs
    legacy_card = legacy_card.split("configs:\n", 1)[0] + "---\n" + legacy_card.split("---\n", 2)[2]
    api.upload_file(
        path_or_fileobj=legacy_card.encode("utf-8"),
        path_in_repo="README.md",
        repo_id=LEGACY_FINAL_REPO_ID,
        repo_type="dataset",
        commit_message="Update legacy mirror README to point to canonical pranay5255/SolBaxBench and pranay5255/solbaxbench-trajectories",
    )

    info = api.repo_info(repo_id=SUITE_REPO_ID, repo_type="dataset")
    receipt = {
        "schema_version": "solbaxbench.fg8_hf_dataset.v2",
        "published_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "repo_id": SUITE_REPO_ID,
        "url": f"https://huggingface.co/datasets/{SUITE_REPO_ID}",
        "legacy_mirror_url": f"https://huggingface.co/datasets/{LEGACY_FINAL_REPO_ID}",
        "private": bool(info.private),
        "sha": info.sha,
        "commit_oid": getattr(commit_info, "oid", None),
        "families_total": 61,
        "tasks_uploaded": copied_tasks,
        "splits": {"train": 184, "validation": 43, "test_realworld_heldout": 48},
        "configs": ["eval_suite", "prompts", "grpo", "sdpo"],
        "total_bytes": total_bytes,
        "total_mb": round(total_bytes / (1024**2), 2),
        "elapsed_seconds": round(time.monotonic() - started, 1),
    }
    (FG8_DIR / "hf_dataset_manifest.json").write_text(
        json.dumps(receipt, indent=2) + "\n", encoding="utf-8"
    )
    print(
        f"[SolBaxBench] Published {receipt['url']} "
        f"(public={not receipt['private']}, sha={str(receipt['sha'])[:12]}..., {receipt['elapsed_seconds']}s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
