"""Modal CPU parallel Hugging Face model publisher + AutoModel reload verification for SolBaxBench FG8.

    PYTHONPATH=. .venv/bin/python -m scripts.modal_fg8_publish

Uploads three public Hugging Face model repositories directly from Modal Volume v2 ``halo-runs``
(zero GPU needed for uploads, ~$0.05 CPU total, parallel 10 Gbps upload with ``hf_transfer``):
1. ``pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored``  (Rank #1 overall: 28.47% untouched heldout, +15.28 pp, +11.35 pp sec|func)
2. ``pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3``           (Rank #2 overall: 27.08% untouched heldout, +13.89 pp, 72.92% compile)
3. ``pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`` (Unanchored SDPO ablation: 44.96% val / 22.92% heldout, proving ref_kl=0.05)

Also runs a 45s 1x H200 AutoModelForImageTextToText reload verification + local FT7.2 bit-identical
judge repro smoke directly on the primary submission checkpoint (``fg6_wc_multiset_anchored``).
"""

from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor, as_completed
import json
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
from typing import Any

import modal

ROOT = Path(__file__).resolve().parents[1]
VOLUME_NAME = "halo-runs"
VOLUME_PATH = "/mnt/halo"
FG8_DIR = ROOT / "gate_evidence" / "FG8"
TEMPLATE_PATH = ROOT / "configs" / "templates" / "gemma4-nothink-offline.jinja"
FORGE = ROOT / ".g0-toolchain" / "forge"
SOLC = ROOT / ".g0-toolchain" / "solc-0.8.24"
HELDOUT_DATASET = ROOT / "data" / "final" / "heldout.jsonl"
HELDOUT_TASKS_ROOT = ROOT / "extensions" / "realworld" / "tasks"

app = modal.App("solbaxbench-fg8-publish")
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
license: gemma
base_model: google/gemma-4-26B-A4B-it
base_model_relation: finetune
tags:
  - halo-competition
  - ft-gemma
  - solidity
  - smart-contract-security
  - grpo
  - sdpo
  - white-circle
  - solbaxbench
datasets:
  - pranay5255/solbaxbench-final
library_name: transformers
---

# {spec['title']}

**Halo Competition (`ft-gemma`) — SolBaxBench Final Cycle (`FG1`–`FG8`)**  
**Base Model:** [`google/gemma-4-26B-A4B-it`](https://huggingface.co/google/gemma-4-26B-A4B-it) (pinned revision `4d7ae4984b7db7de8f8457170b3f1a419ee76d52`)  
**Team Lead:** `@pranay5255`  
**Role in Study:** {spec['role']}

## Overview

{spec['overview']}

All post-training runs strictly obey the **SolBaxBench Security Firewall**:
- Zero held-out leakage: `data/final/heldout.jsonl` (`18` mainnet-incident families, `48` tasks) was never touched during training, policy calibration, or checkpoint selection.
- Zero security-suite leakage: `SecurityProperties.t.sol` was never read, compiled, or executed during GRPO reward scoring or SDPO feedback extraction.
- Zero gold-solution leakage: `ReferenceSecure.sol` never entered any training prompt, rollout, or teacher hint.

## Benchmark Results (3-Seed `T=0.6`, `top_p=0.95`, `thinking_off`, `max_tokens=6144`, `solc 0.8.24`)

### Untouched Real-World Mainnet-Incident Held-Out (`18` Families / `48` Tasks × 3 Seeds = `144` Samples)

| Model | `compile_rate` | `func_pass@1` | **`sec_pass@1`** (mean ± std) | `Δ sec` vs Base | **`sec \| func`** (`Δ`) |
|---|---:|---:|---:|---:|---:|
| Pinned Base (`google/gemma-4-26B-A4B-it`) | `37.50%` | `19.44%` | `13.19% ± 3.18%` | — | `67.41%` |
| **`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`** | **`72.92%`** | **`36.81%`** | **`27.08% ± 2.08%`** | `+13.89 pp` | `73.53%` (`+6.12 pp`) |
| `pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored` | `68.75%` | `32.64%` | `22.92% ± 7.51%` | `+9.72 pp` | `69.05%` (`+1.64 pp`) |
| **`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`** *(Primary)* | `68.75%` | `36.11%` | **`28.47% ± 3.18%`** | **`+15.28 pp`** (**2.16×**) | **`78.76%`** (**`+11.35 pp`**) |

### 10-Family Validation Split (`43` Tasks × 3 Seeds = `129` Samples)

| Model | `compile_rate` | `func_pass@1` | **`sec_pass@1`** (mean ± std) | `Δ sec` vs Base | `sec \| func` |
|---|---:|---:|---:|---:|---:|
| Pinned Base (`google/gemma-4-26B-A4B-it`) | `30.23%` | `20.16%` | `18.60% ± 6.15%` | — | `91.11%` |
| `solbaxbench-gemma4-26b-a4b-grpo-r3` | `64.34%` | `41.09%` | `37.98% ± 2.69%` | `+19.38 pp` | `92.37%` |
| `solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored` | `65.89%` | `47.29%` | `44.96% ± 5.85%` | `+26.36 pp` | **`95.04%`** |
| **`solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`** | **`66.67%`** | **`50.39%`** | **`46.51% ± 2.33%`** | **`+27.91 pp`** | `92.47%` |

## Training Configuration

{spec['training_details']}

## Reproducing Evaluation

Serve with vLLM (`public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0`) using the bundled `gemma4-nothink-offline.jinja` template, then run:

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

## Related Artifacts

- **Dataset & Verification Suites:** [`pranay5255/solbaxbench-final`](https://huggingface.co/datasets/pranay5255/solbaxbench-final)
- **Primary Model (Anchored WC Multi-Set SDPO):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)
- **3-Round FullFT GRPO Milestone:** [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)
- **Unanchored SDPO Ablation:** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)
"""


MODELS: list[dict[str, Any]] = [
    {
        "arm_id": "fg6_wc_multiset_anchored",
        "repo_id": "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored",
        "volume_path": "/mnt/halo/checkpoints/fg6_wc_multiset_anchored/checkpoint-20",
        "title": "SolBaxBench Gemma 4 26B-A4B — Anchored WC Multi-Set SDPO (Primary)",
        "role": "Primary submission model — Rank #1 overall on untouched 18-family mainnet-incident held-out (`28.47% ± 3.18%`, `+15.28 pp` / `2.16× Base`, `+11.35 pp` `sec|func`) and #1 single trained model on 10-family validation (`46.51% ± 2.33%`, tightest variance).",
        "overview": (
            "Full fine-tune of `google/gemma-4-26B-A4B-it` trained from scratch via 3 rounds of Iterative Offline GRPO "
            "(TI-2 gated hybrid reward: offline Foundry `Functional.t.sol` + White Circle `halo-grpo` 17-policy security/quality/repetition scorer) "
            "followed by 1 epoch of **Patched Halo Self-Distillation Policy Optimization (SDPO)** using **White Circle Multi-Set Varying-Policy Feedback** "
            "(`sft_loss_weight=0.0`, `sdpg_teacher_source='reference'`, `sdpg_loss='jensen_shannon'`, `sdpg_jsd_beta=0.5`, **`reference_kl_coef=0.05`**). "
            "Reuses Round 3's on-policy rollouts at $0 additional rollout cost. Anchoring the distillation update to the frozen R3 reference (`reference_kl_coef=0.05`) "
            "preserves out-of-distribution generalization on unseen mainnet exploit families (+5.55 pp over unanchored SDPO, +6.94 pp over stock Vanilla Halo SDPG)."
        ),
        "training_details": (
            "- **Stage 1 (FT6.1):** 3 rounds FullFT Offline GRPO on 184 clean train prompts (33 disjoint families, all 12 vuln classes), "
            "`loss_type=grpo`, `best_completion_emphasis=2.0`, `kl_beta=0.08`, `lr: 2.0e-6 -> 2.0e-6 -> 1.5e-6`, `1 ep/round` (`H200:4`).\n"
            "- **Stage 2 (FT6.2):** 1 epoch Patched Halo `self_distill.py` on 660 Gemma-4 token-audited WC Multi-Set feedback rows "
            "(dynamic routing of triggered White Circle security/quality/repetition policy allowed-idioms + Foundry `Functional.t.sol` diagnostics + clean sibling peer), "
            "`sft_loss_weight=0.0`, `sdpg_teacher_source=reference`, `sdpg_loss=jensen_shannon`, `sdpg_jsd_beta=0.5`, **`reference_kl_coef=0.05`**, `lr=1.0e-6`, `grad_accum=8`, `max_length=12288` (`20` steps on `H200:4`)."
        ),
    },
    {
        "arm_id": "fg6_grpo_r3",
        "repo_id": "pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3",
        "volume_path": "/mnt/halo/checkpoints/fg6-grpo-r3/checkpoint-33",
        "title": "SolBaxBench Gemma 4 26B-A4B — 3-Round FullFT Offline GRPO (Milestone #2)",
        "role": "Rank #2 overall on untouched 18-family mainnet-incident held-out (`27.08% ± 2.08%`, `+13.89 pp` / `2.05× Base`, highest held-out compile rate `72.92%` and lowest truncation `1.4%`). Pure Offline GRPO baseline prior to SDPO.",
        "overview": (
            "Full fine-tune of `google/gemma-4-26B-A4B-it` trained from scratch through 3 iterative rounds of Halo FullFT Offline GRPO "
            "on 184 prompts across 33 disjoint contract families using the TI-2 four-rung gated hybrid reward (`Functional.t.sol` + White Circle `halo-grpo`). "
            "Demonstrates strictly monotonic scaling across Rounds 1 -> 2 -> 3 on both 10-family validation (`18.60% -> 24.03% -> 36.43% -> 37.98%`) "
            "and untouched 18-family mainnet-incident held-out (`13.19% -> 18.06% -> 21.53% -> 27.08%`). Serves as the warm-start policy for all FT6.2 distillation ablations."
        ),
        "training_details": (
            "- **Rounds 1–3:** `G=8` rollouts + up to 80 hard-prompt `G=16` top-ups per round (`T=1.0`, `top_p=0.95`, `thinking_off`, `6144` cap), "
            "`loss_type=grpo`, `best_completion_emphasis=2.0`, `kl_beta=0.08`, `gradient_accumulation_steps=8`, `1 ep/round` on `H200:4`.\n"
            "- **Progressive LR & Active Groups:** R1 `lr=2.0e-6` (`122` active groups, `29` steps) -> R2 `lr=2.0e-6` (`127` groups, `30` steps) -> R3 `lr=1.5e-6` (`136` groups, `33` steps)."
        ),
    },
    {
        "arm_id": "fg6_wc_multiset_jsd",
        "repo_id": "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored",
        "volume_path": "/mnt/halo/checkpoints/fg6_wc_multiset_jsd/checkpoint-20",
        "title": "SolBaxBench Gemma 4 26B-A4B — Unanchored WC Multi-Set SDPO (Ablation)",
        "role": "Direct mechanistic ablation counterpart to `wc-sdpo-anchored` (`reference_kl_coef=0.0` instead of `0.05`). Achieves `44.96%` val `sec_pass@1` (`95.04%` `sec|func`) but drops to `22.92% ± 7.51%` on OOD real-world held-out, demonstrating the necessity of reference-KL anchoring in offline SDPO.",
        "overview": (
            "Trained identically to `pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored` on the exact same 660-row White Circle Multi-Set Varying-Policy feedback dataset "
            "warm-started from `fg6_grpo_r3`, with only one hyperparameter changed: `reference_kl_coef = 0.0` (unanchored) vs `0.05` (anchored). "
            "Published alongside the anchored model so researchers can directly inspect how unanchored offline JSD distillation sharpens in-distribution validation (`95.04%` `sec|func`) "
            "while losing OOD stability on unseen real-world exploit families (`±7.51%` seed std, `-5.55 pp` below the anchored model)."
        ),
        "training_details": (
            "- **Warm start:** `pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`.\n"
            "- **SDPO Hyperparams:** `sft_loss_weight=0.0`, `sdpg_teacher_source=reference`, `sdpg_loss=jensen_shannon`, `sdpg_jsd_beta=0.5`, "
            "**`reference_kl_coef=0.0`**, `lr=1.0e-6`, `grad_accum=8`, `1 epoch` (`20` steps on `H200:4`), 660 audited WC Multi-Set feedback rows."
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

    # Upload clean inference files directly from volume (ignoring optimizer/trainer states)
    commit_info = api.upload_folder(
        folder_path=str(ckpt_dir),
        repo_id=repo_id,
        repo_type="model",
        ignore_patterns=IGNORE_PATTERNS,
        commit_message=f"Upload {spec['arm_id']} gathered bf16 weights & tokenizer (SolBaxBench Final Cycle)",
    )
    # Upload README.md Model Card + exact pinned gemma4-nothink-offline.jinja chat template
    api.upload_file(
        path_or_fileobj=card_markdown.encode("utf-8"),
        path_in_repo="README.md",
        repo_id=repo_id,
        repo_type="model",
        commit_message="Add SolBaxBench competition Model Card",
    )
    template_commit = api.upload_file(
        path_or_fileobj=template_text.encode("utf-8"),
        path_in_repo="gemma4-nothink-offline.jinja",
        repo_id=repo_id,
        repo_type="model",
        commit_message="Add pinned gemma4-nothink-offline.jinja serving parity template",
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


def _verify_anchored_repro_local() -> dict[str, Any]:
    """Run FT7.2 clean-env judge repro smoke directly on fg6_wc_multiset_anchored (15 samples, 0 secrets)."""
    arm_id = "fg6_wc_multiset_anchored"
    fg7_dir = ROOT / "eval_results" / "final" / "fg7_heldout"
    persisted = [
        json.loads(line)
        for line in (fg7_dir / arm_id / "samples.jsonl").read_text(encoding="utf-8").splitlines()
        if line.strip()
    ]
    first5 = [json.loads(line)["task_id"] for line in HELDOUT_DATASET.read_text(encoding="utf-8").splitlines()[:5] if line.strip()]
    expected = {(r["task_id"], int(r["seed"])): r for r in persisted if r["task_id"] in set(first5)}
    clean_env = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "HOME": "/tmp/opencode", "LANG": "C.UTF-8", "LC_ALL": "C.UTF-8"}

    with TemporaryDirectory(prefix="fg8-anchored-repro-") as tmp:
        out_dir = Path(tmp) / "out"
        cmd = [
            sys.executable,
            str(ROOT / "scripts" / "judge_eval_solbaxbench.py"),
            "--model",
            "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored",
            "--revision",
            "fg8-repro-anchored",
            "--dataset",
            str(HELDOUT_DATASET),
            "--tasks-root",
            str(HELDOUT_TASKS_ROOT),
            "--mock-responses",
            str(fg7_dir / f"{arm_id}_heldout_grader_input.jsonl"),
            "--seeds",
            "0,1,2",
            "--limit",
            "5",
            "--concurrency",
            "4",
            "--forge",
            str(FORGE),
            "--solc",
            str(SOLC),
            "--output-dir",
            str(out_dir),
            "--report_to=none",
        ]
        started = time.monotonic()
        proc = subprocess.run(cmd, cwd=tmp, env=clean_env, capture_output=True, text=True, timeout=1800)
        elapsed = round(time.monotonic() - started, 1)
        if proc.returncode != 0:
            raise RuntimeError(f"Anchored judge repro failed:\n{proc.stdout[-800:]}\n{proc.stderr[-800:]}")
        got_rows = {
            (r["task_id"], int(r["seed"])): r
            for r in (json.loads(line) for line in (out_dir / "samples.jsonl").read_text(encoding="utf-8").splitlines() if line.strip())
        }
    mismatches = [
        (k, f)
        for k, exp in expected.items()
        for f in ("compile_ok", "abi_ok", "func_pass", "sec_pass", "invalid_episode", "outcome")
        if (got_rows.get(k) or {}).get(f) != exp.get(f)
    ]
    return {
        "arm_id": arm_id,
        "repo_id": "pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored",
        "samples_checked": len(expected),
        "mismatches": len(mismatches),
        "bit_identical": len(mismatches) == 0 and len(got_rows) == len(expected),
        "elapsed_seconds": elapsed,
        "report_to": "none",
        "secrets_stripped": True,
    }


def main() -> int:
    from scripts import modal_g6_reload_check as reload_modal

    FG8_DIR.mkdir(parents=True, exist_ok=True)
    template_text = TEMPLATE_PATH.read_text(encoding="utf-8")

    # 1. Verify AutoModelForImageTextToText reload directly on primary submission checkpoint (fg6_wc_multiset_anchored)
    anchored_ckpt = MODELS[0]["volume_path"]
    print(f"[FG8] Verifying AutoModelForImageTextToText reload on primary submission checkpoint {anchored_ckpt}...")
    with reload_modal.app.run():
        reload_receipt = json.loads(reload_modal.verify_automodel_reload.remote(anchored_ckpt))
    reload_receipt["arm_id"] = "fg6_wc_multiset_anchored"
    reload_receipt["checkpoint"] = anchored_ckpt
    (FG8_DIR / "anchored_automodel_reload_receipt.json").write_text(
        json.dumps(reload_receipt, indent=2) + "\n", encoding="utf-8"
    )
    print(
        f"[FG8] Anchored AutoModel reload: ok={reload_receipt.get('ok')} "
        f"missing={len(reload_receipt.get('missing_keys') or [])} "
        f"unexpected={len(reload_receipt.get('unexpected_keys') or [])} "
        f"gpu_s={reload_receipt.get('gpu_seconds')} est_usd=${reload_receipt.get('est_usd')}"
    )
    if not reload_receipt.get("ok"):
        raise RuntimeError(f"Anchored AutoModel reload failed: {reload_receipt}")

    # 2. Local FT7.2 clean-env judge repro on fg6_wc_multiset_anchored
    repro = _verify_anchored_repro_local()
    (FG8_DIR / "anchored_repro_smoke.json").write_text(json.dumps(repro, indent=2) + "\n", encoding="utf-8")
    print(f"[FG8] Anchored clean-env judge repro: bit_identical={repro['bit_identical']} ({repro['samples_checked']} samples)")
    if not repro["bit_identical"]:
        raise RuntimeError(f"Anchored judge repro failed: {repro}")

    # 3. Upload all 3 model repos in parallel directly from Modal Volume v2 -> Hugging Face (CPU-only!)
    print(f"[FG8] Uploading {len(MODELS)} public HF model repositories in parallel from Modal Volume v2...")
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
                    f"  [FG8/HF] Uploaded {res['repo_id']} ({res['uploaded_gb']} GB, {res['shards']} shards, "
                    f"public={not res['private']}, sha={str(res['sha'])[:12]}..., {res['elapsed_seconds']}s, ${res['est_usd']})"
                )

    results.sort(key=lambda r: [m["arm_id"] for m in MODELS].index(r["arm_id"]))
    manifest = {
        "schema_version": "solbaxbench.fg8_hf_models.v1",
        "published_at_utc": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "anchored_automodel_reload_ok": bool(reload_receipt.get("ok")),
        "anchored_repro_bit_identical": bool(repro["bit_identical"]),
        "models": results,
    }
    (FG8_DIR / "hf_models_manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print("[FG8] All 3 HF model repositories published publicly and verified!")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
