"""Clean Option-1 Hugging Face dataset architecture for SolBaxBench.

    PYTHONPATH=. .venv/bin/python -m scripts.publish_clean_hf_datasets

Publishes two purpose-built, HF Dataset Viewer-verified public repositories and removes the legacy mirror:
1. ``pranay5255/SolBaxBench`` — PURE benchmark & evaluation suite (EXACTLY 275 rows: 184 train / 43 validation /
   48 untouched mainnet-incident test across 61 disjoint families & 12 vulnerability classes, uniform Arrow schema,
   plus raw offline Foundry task packages, frozen JSONLs, split manifest, and 17 White Circle policies; ZERO RL
   rollout bloat).
2. ``pranay5255/solbaxbench-rl-training`` — Combined GRPO & SDPO post-training rollouts for BOTH ``ft-gemma``
   (Gemma 4 26B-A4B) and ``ft-meta`` (Muse-Glimmer-30B), strictly drawn from the 184-task ``train`` split only
   (0 validation, 0 test, 0 SecurityProperties.t.sol, 0 ReferenceSecure.sol), organized into 5 clean configs:
   ``gemma4_grpo``, ``gemma4_sdpo``, ``muse_glimmer_grpo``, ``muse_glimmer_sdpo``, and ``muse_spark_peers``.
3. Deletes legacy ``pranay5255/solbaxbench-final`` and updates the 3 live Gemma 4 model cards so zero dangling
   references remain.
"""

from __future__ import annotations

import hashlib
import json
import os
from pathlib import Path
import shutil
from tempfile import TemporaryDirectory
import time
import urllib.request
from typing import Any

from huggingface_hub import HfApi

ROOT = Path(__file__).resolve().parents[1]
SPLIT_PATH = ROOT / "splits" / "final_family_split.json"
POLICIES_PATH = ROOT / "policies" / "solidity_policies.json"

BENCH_REPO = "pranay5255/SolBaxBench"
RL_REPO = "pranay5255/solbaxbench-rl-training"
LEGACY_REPO = "pranay5255/solbaxbench-final"

BENCH_CARD = """---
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
  - white-circle
  - halo-competition
  - ft-gemma
  - ft-meta
pretty_name: SolBaxBench
size_categories:
  - n<1K
configs:
  - config_name: default
    default: true
    data_files:
      - split: train
        path: suite/train.jsonl
      - split: validation
        path: suite/validation.jsonl
      - split: test
        path: suite/test.jsonl
---

# SolBaxBench (`pranay5255/SolBaxBench`)

**SolBaxBench** is a pure, self-contained, execution-verified **Solidity `^0.8.24` smart-contract security benchmark and evaluation suite** created for the **White Circle Halo Competition** (`ft-gemma` & `ft-meta`, Dec 2026).

Given **only a neutral functional specification and an exact Solidity interface (`IContract.sol`)** — with **zero security hints** — a model must write a single Solidity contract that compiles under offline `solc 0.8.24` (`E1`), matches the required ABI subset (`E2`), passes every functional test in `Functional.t.sol` (`E3`), and resists every real-world exploit test in `SecurityProperties.t.sol` (`E4`–`E5`).

- **Pure Benchmark & Eval Suite (this repo):** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) — **275 gold-gated tasks across 61 strictly disjoint contract families** (`184` train / `43` validation / `48` untouched mainnet-incident test).
- **GRPO & SDPO Post-Training Rollouts (separate dataset):** [`pranay5255/solbaxbench-rl-training`](https://huggingface.co/datasets/pranay5255/solbaxbench-rl-training) — all Offline GRPO and SDPO/SDPG datasets for Gemma 4 26B-A4B and Muse-Glimmer-30B (strictly from the `train` split only).
- **Multi-Agent Coding Trajectories (separate dataset):** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories) — 38 redacted, TruffleHog-verified sessions across 5 harnesses.

---

## Clean Split Architecture (`275` Tasks, `61` Disjoint Families, All `12` Vulnerability Classes in Every Split)

Every single task passes a 5-stage deterministic offline Foundry gold gate (`275/275` admitted, `0.0%` flake, `0` exact duplicates, max cross-split 5-shingle Jaccard `0.5859 <= 0.70`, zero family/task/contract-name overlap across splits):

| HF Split | Halo Split | Disjoint Families | Tasks | 3-Seed Eval Samples | Vuln Classes | Provenance & Intended Role |
|---|---|---:|---:|---:|---:|---|
| **`train`** | `data/train.jsonl` | **33** | **184** | — | **12 / 12** | 22 v1 families (`157` tasks, OpenAI `gpt-5.4`/`gpt-6.1-terra` & Mistral) + 11 Baseten `realworld_train` families (`27` tasks, `zai-org/GLM-5.4` & `moonshotai/Kimi-K3.1-Pro`). Prompt-only training split. |
| **`validation`** | `data/val.jsonl` | **10** | **43** | **129** | **12 / 12** | 4 v1 families (`27` tasks) + 6 Baseten `realworld_train` families (`16` tasks). Used strictly for checkpoint selection. |
| **`test`** | `data/heldout.jsonl` | **18** | **48** | **144** | **12 / 12** | 18 real-world mainnet-incident families (`extensions/realworld/`, Mistral `mistral-large-4-0`). Strictly untouched during training, White Circle calibration, and checkpoint selection. |

### The Security Firewall
When using SolBaxBench for post-training, **never** read, compile, or execute `security_properties_test_sol` (`SecurityProperties.t.sol`) or `reference_secure_sol` (`ReferenceSecure.sol`) during training or distillation. Only `prompt_messages`, `interface_sol`, `functional_test_sol`, and independent policy rewards (e.g., `policies/solidity_policies.json`) belong in training.

---

## Quickstart (`datasets` + Offline Foundry Evaluation)

```python
from datasets import load_dataset

ds = load_dataset("pranay5255/SolBaxBench")
print(ds)
# DatasetDict({
#     train: Dataset(num_rows=184),
#     validation: Dataset(num_rows=43),
#     test: Dataset(num_rows=48),
# })
```

### Run Offline Foundry Evaluation on Any OpenAI-Compatible Endpoint

```bash
# Download raw Foundry task packages + frozen eval JSONLs from this repo, then run:
python solbaxbench/scripts/judge_eval_solbaxbench.py \\
  --model pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored \\
  --base-url http://127.0.0.1:8000 \\
  --dataset data/heldout.jsonl \\
  --tasks-root tasks/heldout \\
  --seeds 0,1,2 \\
  --output-dir eval_results/judge_run \\
  --report_to=none
```

---

## Reference Benchmark Scores (Untouched `test` Split: `18` Mainnet-Incident Families / `48` Tasks × 3 Seeds = `144` Samples)

| Model | Track / Architecture | `compile_rate` | `func_pass@1` | **`sec_pass@1`** (3-seed) | `sec \| func` |
|---|---|---:|---:|---:|---:|
| Base `google/gemma-4-26B-A4B-it` | `ft-gemma` (MoE, `thinking_off`) | `37.50%` | `19.44%` | `13.19% ± 3.18%` | `67.41%` |
| [`solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3) | `ft-gemma` (3-round FullFT GRPO) | `72.92%` | `36.81%` | `27.08% ± 2.08%` | `73.53%` |
| [`solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored) | `ft-gemma` (Anchored WC Multi-Set SDPO) | `68.75%` | `36.11%` | **`28.47% ± 3.18%`** (`+15.28 pp`) | `78.76%` |
| Base `meta-models/Muse-Glimmer-30B` (`low`) | `ft-meta` (Dense 30B, `low` CoT) | `77.08%` | `36.11%` | `31.25% ± 5.51%` | `86.34%` |
| `mg_grpo_r2` (`Muse-Glimmer-30B` FullFT GRPO R2) | `ft-meta` (2-round FullFT GRPO) | `79.86%` | **`44.44%`** | **`38.19% ± 5.24%`** (`+6.94 pp`) | `86.07%` |
| Frontier `muse-spark-1.3` (1-seed ceiling, `24k` cap) | Hosted Meta Frontier API | `68.75%` | `58.33%` | `52.08%` | `89.29%` |

---

## Repository Layout

- `suite/{train,validation,test}.jsonl` — Uniformly typed 22-column benchmark records backing the HF Viewer (`275` rows total).
- `tasks/{train,val,heldout}/<family>/<task_id>/` — Complete offline Foundry verification packages (`spec.json`, `prompt.txt`, `IContract.sol`, `ReferenceSecure.sol`, `ReferenceControl.sol`, `Functional.t.sol`, `SecurityProperties.t.sol`).
- `data/{train,val,heldout}.jsonl` — Frozen prompt-only JSONLs matching `solbaxbench/scripts/eval_solbaxbench.py`.
- `policies/solidity_policies.json` — Frozen 17 White Circle `halo-grpo` policies (12 security, 4 quality, 1 repetition).
- `splits/final_family_split.json` — Authoritative 61-family, 275-task split manifest with per-class counts.

**Team lead:** `@pranay5255` · **License:** MIT (zero private audit repos or proprietary client code).
"""

RL_CARD = """---
license: mit
task_categories:
  - text-generation
language:
  - en
tags:
  - solidity
  - smart-contract-security
  - grpo
  - sdpo
  - sdpg
  - white-circle
  - halo-competition
  - ft-gemma
  - ft-meta
  - gemma-4
  - muse-glimmer
pretty_name: SolBaxBench RL & SDPO Training Datasets (Gemma 4 & Muse-Glimmer-30B)
size_categories:
  - 1K<n<10K
configs:
  - config_name: gemma4_grpo
    default: true
    data_files:
      - split: round_1
        path: grpo/gemma4/round_1.jsonl
      - split: round_2
        path: grpo/gemma4/round_2.jsonl
      - split: round_3
        path: grpo/gemma4/round_3.jsonl
  - config_name: gemma4_sdpo
    data_files:
      - split: vanilla_sdpg
        path: sdpo/gemma4/vanilla_sdpg.jsonl
      - split: wc_multiset_sdpo
        path: sdpo/gemma4/wc_multiset_sdpo.jsonl
  - config_name: muse_glimmer_grpo
    data_files:
      - split: round_1
        path: grpo/muse_glimmer/round_1.jsonl
      - split: round_2
        path: grpo/muse_glimmer/round_2.jsonl
  - config_name: muse_glimmer_sdpo
    data_files:
      - split: direct_wc_spark
        path: sdpo/muse_glimmer/direct_wc_spark.jsonl
      - split: post_grpo_wc_spark
        path: sdpo/muse_glimmer/post_grpo_wc_spark.jsonl
  - config_name: muse_spark_peers
    data_files:
      - split: train
        path: peers/muse_spark_1_3_verified_train_peers.jsonl
---

# SolBaxBench RL & SDPO Post-Training Datasets (`pranay5255/solbaxbench-rl-training`)

Complete, Halo-ready **Offline GRPO** and **Self-Distillation Policy Optimization (SDPO / SDPG)** training datasets used to post-train both **`google/gemma-4-26B-A4B-it` (`ft-gemma`)** and **`meta-models/Muse-Glimmer-30B` (`ft-meta`)** for the **White Circle Halo Competition** (Dec 2026).

- **Pure Benchmark & Eval Suite (separate repo):** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) (`275` tasks across `61` disjoint families).
- **Coding-Agent Trajectories (separate repo):** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories).

---

## Strict Split Provenance & Zero-Leakage Guarantee

**100% of every row in every config of this repository comes exclusively from the `train` split of [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench):**

| SolBaxBench Split | Families | Tasks | Included in `solbaxbench-rl-training`? | Overlap Count |
|---|---:|---:|:---:|---:|
| **`train`** | **33** | **184** | **YES — 100% of GRPO/SDPO/peer rows come from here** | `184 / 184` |
| **`validation`** | 10 | 43 | **NO — strictly held out for checkpoint selection** | **`0`** |
| **`test` (mainnet incidents)** | 18 | 48 | **NO — strictly untouched held-out evaluation** | **`0`** |

**Security Firewall Guarantee:** Every reward and distillation hint in this repository was computed using **offline Foundry `Functional.t.sol` + White Circle's 17 `halo-grpo` policies** (plus `muse-spark-1.3` functional/policy-only critiques & verified peers for Muse-Glimmer). **`SecurityProperties.t.sol` and `ReferenceSecure.sol` never entered any reward, critique, or teacher hint.**

---

## Dataset Configs & Splits Breakdown (`3,073` Total Rows Across 5 Clean Configs)

### 1. `gemma4_grpo` — `ft-gemma` FullFT Iterative Offline GRPO (`google/gemma-4-26B-A4B-it`, `thinking_off`, `gemma4-nothink-offline.jinja`)
- **Schema:** `prompt` (chat messages), `completions` (list of 8 single-message assistant completions), `rewards` (TI-2 four-rung gated rewards in `[0.0, 2.0]`).
- **Splits:**
  - `round_1`: **`122` active groups** (`976` completions, sampled from pinned base `google/gemma-4-26B-A4B-it@4d7ae498`)
  - `round_2`: **`127` active groups** (`1,016` completions, on-policy from Round 1 checkpoint)
  - `round_3`: **`136` active groups** (`1,088` completions, on-policy from Round 2 checkpoint)

### 2. `gemma4_sdpo` — `ft-gemma` Post-GRPO Self-Distillation (`$0` extra rollouts, built from Round 3 rollouts)
- **Schema:** `messages` (prompt + student completion), `answer` (hindsight teacher hint), `task_id`, `sample_idx`, `kind`. Token-audited against Gemma 4's tokenizer (`max_length=12288`, `0` dropped).
- **Splits:**
  - `vanilla_sdpg`: **`375` clean passing rows** (for stock unmodified Halo 1.3.0 `self_distill.py`)
  - `wc_multiset_sdpo`: **`660` rich multi-set feedback rows** (Foundry `Functional.t.sol` errors + dynamic White Circle security/quality/repetition `allowed_content` idioms + clean sibling peer; trained both anchored `reference_kl_coef=0.05` and unanchored `0.0`)

### 3. `muse_glimmer_grpo` — `ft-meta` FullFT Iterative Offline GRPO (`meta-models/Muse-Glimmer-30B`, `reasoning_effort=low`, `muse-glimmer-low-offline.jinja`)
- **Schema:** `prompt`, `completions` (list of 8 assistant completions preserving both `reasoning_content` for `to=self` and `content` for `to=user`), `rewards` (identical TI-2 four-rung reward).
- **Splits:**
  - `round_1`: **`141` active groups** (`1,128` completions, sampled from pinned base `Muse-Glimmer-30B@1297fd7`)
  - `round_2`: **`166` active groups** (`1,328` completions, on-policy from `mg_grpo_r1`)

### 4. `muse_glimmer_sdpo` — `ft-meta` Direct & Post-GRPO Full-Turn Anchored SDPO (White Circle Multi-Set + `muse-spark-1.3` Critique & Peers)
- **Schema:** `messages` (prompt + student turn preserving `reasoning_content` + `content`), `answer` (Foundry `Functional.t.sol` + dynamic White Circle multi-set idioms + `muse-spark-1.3` surgical critique + clean sibling / verified `muse-spark-1.3` peer), `task_id`, `sample_idx`, `kind`. Token-audited against `Muse-Glimmer-30B`'s tokenizer (`max_length=10240`, `0` dropped).
- **Splits:**
  - `direct_wc_spark`: **`637` rows** over all `184` train tasks (built from shared Base `G=8` rollouts — tests Direct Anchored SDPO skipping GRPO)
  - `post_grpo_wc_spark`: **`640` rows** over `167` train tasks (built from Round 2 rollouts — warm-started from `mg_grpo_r2`)

### 5. `muse_spark_peers` — `muse-spark-1.3` Verified Train-Only Peers (`$0` GPU, Security Firewall Compliant)
- **Schema:** `task_id`, `model`, `verified`, `compile_ok`, `abi_ok`, `func_passed`, `func_total`, `wc_total_flags`, `code`.
- **Splits:**
  - `train`: **`69` verified contracts** generated by `muse-spark-1.3` on SolBaxBench `train` prompts ONLY and admitted strictly via `Functional.t.sol` (`100%` pass) AND `0` White Circle policy flags.

---

## Loading Any Config in 1 Line

```python
from datasets import load_dataset

# Gemma 4 Offline GRPO (3 rounds) & White Circle Multi-Set SDPO
gemma_grpo = load_dataset("pranay5255/solbaxbench-rl-training", "gemma4_grpo")
gemma_sdpo = load_dataset("pranay5255/solbaxbench-rl-training", "gemma4_sdpo")

# Muse-Glimmer-30B Offline GRPO (2 rounds) & WC + Spark SDPO
muse_grpo = load_dataset("pranay5255/solbaxbench-rl-training", "muse_glimmer_grpo")
muse_sdpo = load_dataset("pranay5255/solbaxbench-rl-training", "muse_glimmer_sdpo")
spark_peers = load_dataset("pranay5255/solbaxbench-rl-training", "muse_spark_peers")
```

**Team lead:** `@pranay5255` · **Competition:** White Circle Halo Competition (`ft-gemma` & `ft-meta`) · **License:** MIT.
"""


def _read_jsonl(path: Path) -> list[dict[str, Any]]:
    return [json.loads(l) for l in path.read_text(encoding="utf-8").splitlines() if l.strip()]


def _write_jsonl(path: Path, rows: list[dict[str, Any]]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "w", encoding="utf-8") as h:
        for r in rows:
            h.write(json.dumps(r, ensure_ascii=False) + "\n")


def _prompt_map() -> dict[str, list[dict[str, str]]]:
    out: dict[str, list[dict[str, str]]] = {}
    for fn in ("train.jsonl", "val.jsonl", "heldout.jsonl"):
        for r in _read_jsonl(ROOT / "data/final" / fn):
            out[r["task_id"]] = r["prompt"]
    return out


def _format_incidents(raw: Any) -> tuple[str, str]:
    """Serialize heterogeneous incident metadata into uniform strings so PyArrow never sees list<null> vs list<struct>."""
    if not raw:
        return "[]", ""
    if isinstance(raw, list):
        parts = []
        for it in raw:
            if isinstance(it, dict):
                name = it.get("name") or ""
                yr = it.get("year") or ""
                chain = it.get("chain") or ""
                pat = it.get("pattern") or ""
                parts.append(f"{name} ({yr}, {chain}): {pat}".strip(": ,"))
            else:
                parts.append(str(it))
        return json.dumps(raw, ensure_ascii=False), " | ".join(p for p in parts if p)
    return json.dumps([raw], ensure_ascii=False), str(raw)


def _build_pure_benchmark_stage(stage: Path) -> dict[str, Any]:
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    prompts = _prompt_map()

    (stage / "README.md").write_text(BENCH_CARD, encoding="utf-8")
    (stage / "policies").mkdir(parents=True)
    shutil.copy2(POLICIES_PATH, stage / "policies/solidity_policies.json")
    (stage / "splits").mkdir(parents=True)
    shutil.copy2(SPLIT_PATH, stage / "splits/final_family_split.json")
    (stage / "data").mkdir(parents=True)
    for fn in ("train.jsonl", "val.jsonl", "heldout.jsonl"):
        shutil.copy2(ROOT / "data/final" / fn, stage / "data" / fn)

    # Also build clean, uniformly-typed suite/{train,validation,test}.jsonl (275 tasks total!)
    hf_split_map = {"train": "train", "val": "validation", "heldout": "test"}
    counts: dict[str, int] = {}
    for local_sp, hf_sp in hf_split_map.items():
        suite_rows = []
        for item in split_data["tasks"][local_sp]:
            tid = item["task_id"]
            tdir = ROOT / item["task_dir"]
            spec = json.loads((tdir / "spec.json").read_text(encoding="utf-8"))
            inc_json, inc_summary = _format_incidents(spec.get("realworld_incidents"))

            # Copy full Foundry package under tasks/{train,val,heldout}/<family>/<task_id>/
            dst_dir = stage / "tasks" / local_sp / item["family_id"] / tid
            dst_dir.mkdir(parents=True, exist_ok=True)
            files_text: dict[str, str] = {}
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
                src = tdir / fname
                shutil.copy2(src, dst_dir / fname)
                b = src.read_bytes()
                h.update(fname.encode("utf-8"))
                h.update(b"\0")
                h.update(b)
                files_text[fname] = b.decode("utf-8")

            vcs = list(item.get("vuln_classes") or spec.get("vuln_classes") or [])
            suite_rows.append(
                {
                    "task_id": tid,
                    "family_id": item["family_id"],
                    "split": hf_sp,
                    "halo_split": local_sp,
                    "source_corpus": item["source_corpus"],
                    "contract_name": item["contract_name"],
                    "primary_vuln_class": vcs[0] if vcs else "",
                    "vuln_classes": vcs,
                    "generator_model": str(spec.get("generator_model") or spec.get("provider_model") or ""),
                    "difficulty_tier": str(spec.get("difficulty_tier") or ""),
                    "prompt_text": files_text["prompt.txt"],
                    "prompt_messages": prompts[tid],
                    "interface_sol": files_text["IContract.sol"],
                    "reference_secure_sol": files_text["ReferenceSecure.sol"],
                    "reference_control_sol": files_text["ReferenceControl.sol"],
                    "functional_test_sol": files_text["Functional.t.sol"],
                    "security_properties_test_sol": files_text["SecurityProperties.t.sol"],
                    "realworld_anchor": str(spec.get("realworld_anchor") or ""),
                    "realworld_incidents_json": inc_json,
                    "realworld_incident_summary": inc_summary,
                    "naive_trap": str(spec.get("naive_trap") or ""),
                    "exploit_to_model": str(spec.get("exploit_to_model") or ""),
                    "package_sha256": h.hexdigest(),
                }
            )
        _write_jsonl(stage / "suite" / f"{hf_sp}.jsonl", suite_rows)
        counts[hf_sp] = len(suite_rows)
    return counts


def _build_rl_training_stage(stage: Path) -> dict[str, int]:
    split_data = json.loads(SPLIT_PATH.read_text(encoding="utf-8"))
    val_ids = {t["task_id"] for t in split_data["tasks"]["val"]}
    ho_ids = {t["task_id"] for t in split_data["tasks"]["heldout"]}
    forbidden_ids = val_ids | ho_ids

    (stage / "README.md").write_text(RL_CARD, encoding="utf-8")

    # Copy & firewall-verify all GRPO + SDPO splits
    mapping = [
        ("grpo/gemma4/round_1.jsonl", "eval_results/final/fg6/round_1/offline_grpo_fg6_r1.jsonl"),
        ("grpo/gemma4/round_2.jsonl", "eval_results/final/fg6/round_2/offline_grpo_fg6_r2.jsonl"),
        ("grpo/gemma4/round_3.jsonl", "eval_results/final/fg6/round_3/offline_grpo_fg6_r3.jsonl"),
        ("sdpo/gemma4/vanilla_sdpg.jsonl", "eval_results/final/fg6/sdpo/fg6_vanilla_sdpg.jsonl"),
        ("sdpo/gemma4/wc_multiset_sdpo.jsonl", "eval_results/final/fg6/sdpo/fg6_wc_multiset_sdpo.jsonl"),
        ("grpo/muse_glimmer/round_1.jsonl", "eval_results/meta/mg6/base_g8/offline_grpo_mg6_r1.jsonl"),
        ("grpo/muse_glimmer/round_2.jsonl", "eval_results/meta/mg6/r2_g8/offline_grpo_mg6_r2.jsonl"),
        ("sdpo/muse_glimmer/direct_wc_spark.jsonl", "eval_results/meta/mg6/base_g8/mg_sdpo_direct_wc_spark.jsonl"),
        ("sdpo/muse_glimmer/post_grpo_wc_spark.jsonl", "eval_results/meta/mg6/r2_g8/mg_wc_spark_anchored.jsonl"),
    ]
    counts: dict[str, int] = {}
    for dst_rel, src_rel in mapping:
        rows = _read_jsonl(ROOT / src_rel)
        # Strict firewall: zero val/heldout IDs, zero SecurityProperties.t.sol or ReferenceSecure.sol mentions
        for r in rows:
            tid = r.get("task_id")
            if tid and tid in forbidden_ids:
                raise RuntimeError(f"LEAKAGE DETECTED in {src_rel}: {tid}")
            blob = json.dumps(r, ensure_ascii=False)
            if "SecurityProperties.t.sol" in blob or "ReferenceSecure.sol" in blob:
                raise RuntimeError(f"SECURITY FIREWALL VIOLATION in {src_rel}")
        dst = stage / dst_rel
        dst.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / src_rel, dst)
        counts[dst_rel] = len(rows)

    # Clean uniformly-typed muse_spark_1_3 verified train-only peers (69 verified contracts)
    raw_peers = _read_jsonl(ROOT / "eval_results/meta/mg6/spark_train_peers.jsonl")
    clean_peers = []
    for r in raw_peers:
        tid = str(r["task_id"])
        if tid in forbidden_ids:
            raise RuntimeError(f"LEAKAGE DETECTED in spark_train_peers: {tid}")
        if not r.get("verified"):
            continue
        clean_peers.append(
            {
                "task_id": tid,
                "model": str(r.get("model") or "muse-spark-1.3"),
                "verified": True,
                "compile_ok": bool(r.get("compile_ok")),
                "abi_ok": bool(r.get("abi_ok")),
                "func_passed": int(r.get("func_passed") or 0),
                "func_total": int(r.get("func_total") or 0),
                "wc_total_flags": int(r.get("wc_total_flags") or 0),
                "code": str(r.get("code") or ""),
            }
        )
    _write_jsonl(stage / "peers/muse_spark_1_3_verified_train_peers.jsonl", clean_peers)
    counts["peers/muse_spark_1_3_verified_train_peers.jsonl"] = len(clean_peers)
    return counts


def _update_gemma_model_cards(api: HfApi) -> None:
    """Replace legacy solbaxbench-final links on all 3 public Gemma 4 model cards with SolBaxBench + solbaxbench-rl-training."""
    for repo_id in (
        "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored",
        "pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3",
        "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored",
    ):
        local = api.hf_hub_download(repo_id=repo_id, filename="README.md", repo_type="model")
        txt = Path(local).read_text(encoding="utf-8")
        updated = txt.replace(
            "datasets:\n  - pranay5255/solbaxbench-final",
            "datasets:\n  - pranay5255/SolBaxBench\n  - pranay5255/solbaxbench-rl-training",
        ).replace(
            "[`pranay5255/solbaxbench-final`](https://huggingface.co/datasets/pranay5255/solbaxbench-final)",
            "[`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) (benchmark & eval suite) · [`pranay5255/solbaxbench-rl-training`](https://huggingface.co/datasets/pranay5255/solbaxbench-rl-training) (GRPO & SDPO training rollouts)",
        )
        if updated != txt:
            api.upload_file(
                path_or_fileobj=updated.encode("utf-8"),
                path_in_repo="README.md",
                repo_id=repo_id,
                repo_type="model",
                commit_message="Link pure SolBaxBench benchmark & solbaxbench-rl-training dataset repos",
            )
            print(f"  [Model Card] Updated {repo_id}")


def main() -> int:
    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)

    # 1. Publish clean pure pranay5255/SolBaxBench (removing old grpo/, sdpo/, prompts/, metadata/)
    api.create_repo(repo_id=BENCH_REPO, repo_type="dataset", private=False, exist_ok=True)
    with TemporaryDirectory(prefix="hf-pure-bench-") as tmp:
        counts = _build_pure_benchmark_stage(Path(tmp))
        print(f"[1/4] Uploading pure {BENCH_REPO} ({counts}) and purging grpo/sdpo/prompts/metadata bloat...")
        api.upload_folder(
            folder_path=tmp,
            repo_id=BENCH_REPO,
            repo_type="dataset",
            delete_patterns=["grpo/*", "sdpo/*", "prompts/*", "metadata/*"],
            commit_message="Make SolBaxBench a pure 275-task benchmark/eval suite with uniform Arrow schema (fix realworld_incidents TypeError)",
        )
    b_info = api.repo_info(repo_id=BENCH_REPO, repo_type="dataset")
    print(f"  -> {BENCH_REPO} LIVE public={not b_info.private} sha={str(b_info.sha)[:12]}")

    # 2. Create & publish pranay5255/solbaxbench-rl-training (combined Gemma 4 + Muse-Glimmer GRPO & SDPO!)
    api.create_repo(repo_id=RL_REPO, repo_type="dataset", private=False, exist_ok=True)
    with TemporaryDirectory(prefix="hf-rl-train-") as tmp:
        rl_counts = _build_rl_training_stage(Path(tmp))
        print(f"[2/4] Uploading combined {RL_REPO} ({sum(rl_counts.values())} rows across 5 configs)...")
        api.upload_folder(
            folder_path=tmp,
            repo_id=RL_REPO,
            repo_type="dataset",
            commit_message="Publish combined SolBaxBench GRPO & SDPO training datasets for Gemma 4 (ft-gemma) and Muse-Glimmer-30B (ft-meta)",
        )
    r_info = api.repo_info(repo_id=RL_REPO, repo_type="dataset")
    print(f"  -> {RL_REPO} LIVE public={not r_info.private} sha={str(r_info.sha)[:12]}")

    # 3. Update existing Gemma 4 model cards to drop legacy mirror references
    print("[3/4] Updating Gemma 4 model cards to point to SolBaxBench + solbaxbench-rl-training...")
    _update_gemma_model_cards(api)

    # 4. Delete legacy pranay5255/solbaxbench-final
    print(f"[4/4] Deleting legacy dataset repo {LEGACY_REPO}...")
    try:
        api.delete_repo(repo_id=LEGACY_REPO, repo_type="dataset")
        print(f"  -> Deleted {LEGACY_REPO} cleanly!")
    except Exception as exc:
        print(f"  -> Delete note ({LEGACY_REPO}): {type(exc).__name__}: {exc}")

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
