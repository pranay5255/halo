"""Modal CPU parallel Hugging Face publisher for SolBaxBench ft-meta (Muse-Glimmer-30B) checkpoints.

    PYTHONPATH=. .venv/bin/python -m scripts.modal_mg8_publish

Uploads three public Hugging Face model repositories directly from Modal Volume v2 ``halo-runs``
(zero GPU needed, ~$0.10 CPU total, parallel 10 Gbps upload with ``hf_transfer``):
1. ``pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2``        (Primary #1: 38.19% untouched heldout, +6.94 pp, 44.44% func)
2. ``pranay5255/solbaxbench-muse-glimmer-30b-sdpo-direct``    (Direct SDPO ablation: skips GRPO, highest compile 83.33%, 30.56% heldout)
3. ``pranay5255/solbaxbench-muse-glimmer-30b-wc-spark-sdpo``  (GRPO R2 -> Anchored WC+Spark SDPO: 32.64% heldout, 86.91% sec|func)
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import time
from typing import Any

import modal

ROOT = Path(__file__).resolve().parents[1]
VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
MG8_DIR = ROOT / "gate_evidence" / "MG8"
TEMPLATE_PATH = ROOT / "configs" / "templates" / "muse-glimmer-low-offline.jinja"

app = modal.App("solbaxbench-mg8-publish")
volume = modal.Volume.from_name(VOLUME_NAME, create_if_missing=True, version=2)
hf_secret = modal.Secret.from_name("solbaxbench-hf")

publish_image = (
    modal.Image.debian_slim(python_version="3.12")
    .pip_install("huggingface_hub>=0.29.0", "hf_transfer>=0.1.9")
    .env({"HF_HUB_ENABLE_HF_TRANSFER": "1"})
)

IGNORE_PATTERNS = [
    "optimizer*",
    "scheduler*",
    "rng_state*",
    "trainer_state.json",
    "training_args.bin",
    "zero_to_fp32.py",
    "global_step*",
    "*.pt",
    "resume_adapter*",
]


def _model_card(spec: dict[str, Any]) -> str:
    return f"""---
license: apache-2.0
base_model: meta-models/Muse-Glimmer-30B
base_model_relation: finetune
tags:
  - halo-competition
  - ft-meta
  - muse-glimmer
  - solidity
  - smart-contract-security
  - grpo
  - sdpo
  - white-circle
  - solbaxbench
datasets:
  - pranay5255/SolBaxBench
  - pranay5255/solbaxbench-rl-training
library_name: transformers
---

# {spec['title']}

**White Circle Halo Competition (`ft-meta`) — SolBaxBench Dense vs. MoE Study**  
**Base Model:** [`meta-models/Muse-Glimmer-30B`](https://huggingface.co/meta-models/Muse-Glimmer-30B) (pinned revision `1297fd7dfeac4598948a5d15886968435c81c2b7`, Apache-2.0, 29.78B dense)  
**Trained With:** [Halo](https://github.com/whitecircle/halo) (`competition` branch) on Modal `B200:4` / `B200:8`  
**Team Lead:** `@pranay5255`  
**Role in Study:** {spec['role']}

## Overview

{spec['overview']}

All runs strictly obey the **SolBaxBench Security Firewall**:
- Zero held-out leakage: `test` (`18` untouched mainnet-incident families / `48` tasks) was never touched during training, White Circle calibration, or checkpoint selection.
- Zero security-suite leakage: `SecurityProperties.t.sol` was never read, compiled, or executed during training or SDPO feedback extraction.
- Zero gold-solution leakage: `ReferenceSecure.sol` never entered any training prompt, rollout, or teacher hint.

## Benchmark Results (3-Seed `T=0.6`, `top_p=0.95`, `reasoning_effort=low`, `max_tokens=8192`, `solc 0.8.24`)

### Untouched Real-World Mainnet-Incident Held-Out (`18` Families / `48` Tasks × 3 Seeds = `144` Samples)

| Model | `compile_rate` | `func_pass@1` | **`sec_pass@1`** (mean ± std) | `Δ sec` vs Base | `sec \\| func` |
|---|---:|---:|---:|---:|---:|
| Pinned Base (`Muse-Glimmer-30B`, `low` CoT) | `77.08%` | `36.11%` | `31.25% ± 5.51%` | — | `86.34%` |
| **`pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2`** *(Pre-Locked #1)* | `79.86%` | **`44.44%`** | **`38.19% ± 5.24%`** | **`+6.94 pp`** | `86.07%` |
| `pranay5255/solbaxbench-muse-glimmer-30b-wc-spark-sdpo` | `70.14%` | `37.50%` | `32.64% ± 3.18%` | `+1.39 pp` | **`86.91%`** |
| `pranay5255/solbaxbench-muse-glimmer-30b-sdpo-direct` | **`83.33%`** | `37.50%` | `30.56% ± 6.70%` | `-0.69 pp` | `80.85%` |
| Frontier `muse-spark-1.3` *(Hosted API ceiling, 1-seed, 24k cap)* | `68.75%` | `58.33%` | `52.08%` | — | `89.29%` |

### 10-Family Validation Split (`43` Tasks × 3 Seeds = `129` Samples)

| Model | `compile_rate` | `func_pass@1` | **`sec_pass@1`** (mean ± std) | `sec \\| func` |
|---|---:|---:|---:|---:|
| Pinned Base (`Muse-Glimmer-30B`, `low` CoT) | `85.27%` | `62.79%` | `60.47% ± 0.00%` | `96.38%` |
| **`pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2`** | `80.62%` | **`64.34%`** | **`62.02% ± 1.34%`** | `96.38%` |
| `pranay5255/solbaxbench-muse-glimmer-30b-sdpo-direct` | `81.40%` | `56.59%` | `54.26% ± 5.37%` | `95.87%` |
| `pranay5255/solbaxbench-muse-glimmer-30b-wc-spark-sdpo` | `77.52%` | `55.04%` | `52.71% ± 8.17%` | `95.59%` |

## Training Configuration

{spec['training_details']}

## Reproducing Evaluation

Serve with vLLM (`public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0`) using `--reasoning-parser muse_glimmer --chat-template muse-glimmer-low-offline.jinja` (bundled in this repo), then run:

```bash
python solbaxbench/scripts/judge_eval_solbaxbench.py \\
  --model {spec['repo_id']} \\
  --base-url http://127.0.0.1:8000 \\
  --dataset solbaxbench/data/final/heldout.jsonl \\
  --tasks-root solbaxbench/extensions/realworld/tasks \\
  --seeds 0,1,2 \\
  --output-dir eval_results/judge_run \\
  --report_to=none
```

## Related SolBaxBench Artifacts

- **Pure Benchmark & Eval Suite (`275` tasks):** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench)
- **Combined GRPO & SDPO Training Datasets:** [`pranay5255/solbaxbench-rl-training`](https://huggingface.co/datasets/pranay5255/solbaxbench-rl-training)
- **Redacted 5-Harness Trajectories:** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories)
- **Companion `ft-gemma` Primary Model (`28.47%` held-out, `+15.28 pp`):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)
"""


MODELS: list[dict[str, Any]] = [
    {
        "arm_id": "mg_grpo_r2",
        "repo_id": "pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2",
        "volume_path": "/mnt/halo/checkpoints/mg6-grpo-r2/checkpoint-40",
        "title": "SolBaxBench Muse-Glimmer-30B — 2-Round FullFT Offline GRPO (Primary ft-meta)",
        "role": "Primary pre-locked ft-meta submission model — Rank #1 on BOTH 10-family validation (`62.02% ± 1.34%`) and untouched 18-family mainnet-incident held-out (`38.19% ± 5.24%`, `+6.94 pp`, `func 44.44%` `+8.33 pp`, closing `33.3%` of the gap to frontier `muse-spark-1.3` at `52.08%`). Highest open-weight score across both tracks.",
        "overview": (
            "Full fine-tune of `meta-models/Muse-Glimmer-30B` (29.78B dense) trained from scratch with Halo Offline GRPO on Modal `B200:4` "
            "over SolBaxBench's 184 train prompts (33 disjoint families, all 12 vulnerability classes) using the TI-2 four-rung gated hybrid reward "
            "(offline Foundry `Functional.t.sol` + frozen 17 White Circle `halo-grpo` policies; zero `SecurityProperties.t.sol`). "
            "Using our pinned `muse-glimmer-low-offline.jinja` parity template (`100%` byte-for-byte parity, `0%` truncation) and dense-calibrated learning rate "
            "(`6e-7` R1 -> `5e-7` R2, stabilizing `positive/kl_mean <= 0.164` and `grad_norm <= 10.5`), Round 2 improved `8/18` untouched mainnet-incident families "
            "(including `rw-batch-transfer-overflow` `50% -> 100%` and `rw-throne-push-refund` `50% -> 83.3%`)."
        ),
        "training_details": (
            "- **Round 1 (`B200:4`):** `141` active groups (`1,128` completions with `reasoning_content`), `loss_type=grpo`, `best_completion_emphasis=2.0`, `kl_beta=0.08`, `lr=6.0e-7`, `grad_accum=8`, `1 ep` (`34` steps).\n"
            "- **Round 2 (`B200:4`):** `166` active groups (`1,328` completions), `loss_type=grpo`, `best_completion_emphasis=2.0`, `kl_beta=0.08`, `lr=5.0e-7`, `grad_accum=8`, `1 ep` (`40` steps, `positive/kl_mean` med `0.033` / max `0.164`, `grad_norm` med `2.78`)."
        ),
    },
    {
        "arm_id": "mg_sdpo_direct_wc_spark",
        "repo_id": "pranay5255/solbaxbench-muse-glimmer-30b-sdpo-direct",
        "volume_path": "/mnt/halo/checkpoints/mg6-sdpo-direct/checkpoint-19",
        "title": "SolBaxBench Muse-Glimmer-30B — Direct Anchored WC+Spark SDPO (Ablation)",
        "role": "Direct full-turn Anchored SDPO ablation skipping GRPO entirely (trained on Base G=8 rollouts with White Circle Multi-Set idioms + `muse-spark-1.3` surgical critiques/peers). Achieves highest held-out compile rate of any model (`83.33%`) while exposing Hindsight-Reasoning Mismatch on `to=self` CoT tokens (`30.56%` held-out).",
        "overview": (
            "Full fine-tune of `meta-models/Muse-Glimmer-30B` trained directly from base `G=8` rollouts using our patched Halo `self_distill.py` "
            "(`sft_loss_weight=0.0`, `sdpg_teacher_source='reference'`, `sdpg_loss='jensen_shannon'`, `reference_kl_coef=0.05`) on `637` token-audited rows "
            "combining Foundry `Functional.t.sol` diagnostics, dynamic White Circle multi-set remediation idioms, and `muse-spark-1.3` surgical critiques/verified peers. "
            "Published for direct Dense-vs-MoE ablation reproducibility: despite smooth `reference_kl <= 0.139` and `83.33%` held-out compilation, full-turn hindsight distillation "
            "doubled `sft_loss` (`0.114 -> 0.222`) on exploratory `to=self` reasoning tokens, contrasting sharply with non-thinking Gemma 4 (`+15.28 pp`)."
        ),
        "training_details": (
            "- **Hardware & Config (`B200:8`):** `637` token-audited rows over `184` train tasks (`max_length=10240`), `sft_loss_weight=0.0`, `sdpg_teacher_source=reference`, "
            "`sdpg_loss=jensen_shannon`, `sdpg_jsd_beta=0.5`, `reference_kl_coef=0.05`, `lr=1.0e-6`, `grad_accum=4`, `1 ep` (`19` steps)."
        ),
    },
    {
        "arm_id": "mg_wc_spark_anchored",
        "repo_id": "pranay5255/solbaxbench-muse-glimmer-30b-wc-spark-sdpo",
        "volume_path": "/mnt/halo/checkpoints/mg6-wc-spark-anchored/checkpoint-19",
        "title": "SolBaxBench Muse-Glimmer-30B — GRPO R2 -> Anchored WC+Spark SDPO (Ablation)",
        "role": "Post-GRPO full-turn Anchored SDPO ablation warm-started from `mg_grpo_r2` (`32.64% ± 3.18%` held-out, highest `sec|func` on ft-meta at `86.91%`, `$0` extra rollouts).",
        "overview": (
            "Full fine-tune of `meta-models/Muse-Glimmer-30B` warm-started from `solbaxbench-muse-glimmer-30b-grpo-r2` and trained for 1 epoch on `640` token-audited "
            "White Circle Multi-Set + `muse-spark-1.3` feedback rows extracted from Round 2 rollouts (`$0` extra rollouts). Kept `reference_kl` ultra-tight (`<= 0.077`, `grad_norm <= 1.87`) "
            "and achieved the highest `sec|func` on `ft-meta` (`86.91%`), while showing the same `to=self` Hindsight-Reasoning Mismatch (`32.64%` vs `38.19%` for `mg_grpo_r2`)."
        ),
        "training_details": (
            "- **Warm Start:** `pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2`.\n"
            "- **Hardware & Config (`B200:8`):** `640` token-audited rows (`max_length=10240`), `sft_loss_weight=0.0`, `sdpg_teacher_source=reference`, "
            "`sdpg_loss=jensen_shannon`, `sdpg_jsd_beta=0.5`, `reference_kl_coef=0.05`, `lr=1.0e-6`, `grad_accum=4`, `1 ep` (`19` steps)."
        ),
    },
]


@app.function(
    image=publish_image,
    volumes={VOLUME_PATH: volume},
    secrets=[hf_secret],
    cpu=8,
    memory=16384,
    timeout=3600,
)
def upload_checkpoint_to_hf(spec: dict[str, Any], card_markdown: str, template_text: str) -> dict[str, Any]:
    from huggingface_hub import HfApi

    started = time.monotonic()
    volume.reload()
    ckpt_dir = Path(spec["volume_path"])
    if not ckpt_dir.is_dir():
        raise RuntimeError(f"Checkpoint directory missing on volume: {ckpt_dir}")
    shards = sorted(p.name for p in ckpt_dir.glob("*.safetensors"))
    if not shards:
        raise RuntimeError(f"No .safetensors shards in {ckpt_dir}")
    total_bytes = sum(
        p.stat().st_size
        for p in ckpt_dir.iterdir()
        if p.is_file() and not any(p.name.startswith(pref) for pref in ("optimizer", "scheduler", "rng_state"))
    )

    token = os.environ.get("HF_TOKEN") or os.environ.get("HUGGING_FACE_HUB_TOKEN")
    api = HfApi(token=token)
    repo_id = spec["repo_id"]
    api.create_repo(repo_id=repo_id, repo_type="model", private=False, exist_ok=True)

    commit_info = api.upload_folder(
        folder_path=str(ckpt_dir),
        repo_id=repo_id,
        repo_type="model",
        ignore_patterns=IGNORE_PATTERNS,
        commit_message=f"Upload {spec['arm_id']} gathered bf16 Muse-Glimmer-30B weights & tokenizer (SolBaxBench ft-meta)",
    )
    api.upload_file(
        path_or_fileobj=card_markdown.encode("utf-8"),
        path_in_repo="README.md",
        repo_id=repo_id,
        repo_type="model",
        commit_message="Add SolBaxBench ft-meta Halo Competition Model Card",
    )
    template_commit = api.upload_file(
        path_or_fileobj=template_text.encode("utf-8"),
        path_in_repo="muse-glimmer-low-offline.jinja",
        repo_id=repo_id,
        repo_type="model",
        commit_message="Add pinned muse-glimmer-low-offline.jinja serving parity template",
    )
    info = api.repo_info(repo_id=repo_id, repo_type="model")
    elapsed = round(time.monotonic() - started, 1)
    est_usd = round(elapsed * (8 * 0.000038 + 16.0 * 0.000006), 4)
    return {
        "arm_id": spec["arm_id"],
        "repo_id": repo_id,
        "url": f"https://huggingface.co/{repo_id}",
        "volume_path": spec["volume_path"],
        "private": bool(info.private),
        "sha": info.sha,
        "weights_commit_oid": getattr(commit_info, "oid", None),
        "template_commit_oid": getattr(template_commit, "oid", None),
        "shards": len(shards),
        "uploaded_bytes": total_bytes,
        "uploaded_gb": round(total_bytes / (1024**3), 2),
        "elapsed_seconds": elapsed,
        "est_usd": est_usd,
    }


def main() -> int:
    MG8_DIR.mkdir(parents=True, exist_ok=True)
    template_text = TEMPLATE_PATH.read_text(encoding="utf-8")
    print(f"[MG8] Uploading {len(MODELS)} public ft-meta HF model repositories in parallel from Modal Volume v2...")
    results: list[dict[str, Any]] = []
    with app.run():
        with ThreadPoolExecutor(max_workers=len(MODELS)) as pool:
            futs = {
                pool.submit(upload_checkpoint_to_hf.remote, spec, _model_card(spec), template_text): spec
                for spec in MODELS
            }
            for fut in as_completed(futs):
                res = fut.result()
                results.append(res)
                print(
                    f"  [MG8/HF] Uploaded {res['repo_id']} ({res['uploaded_gb']} GB, {res['shards']} shards, "
                    f"public={not res['private']}, sha={str(res['sha'])[:12]}..., {res['elapsed_seconds']}s, ${res['est_usd']})"
                )

    results.sort(key=lambda r: [m["arm_id"] for m in MODELS].index(r["arm_id"]))
    manifest = {
        "schema_version": "solbaxbench.mg8_hf_models.v1",
        "published_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "all_public": all(not r["private"] for r in results),
        "models": results,
    }
    (MG8_DIR / "hf_release_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("[MG8] All 3 ft-meta HF model repositories published publicly and verified!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
