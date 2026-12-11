# Submission

## Track

- Track: ft-meta
- Model: meta-models/Muse-Glimmer-30B
- Category (optimization tracks): n/a
- Reference row (optimization tracks): n/a
- Best-use tracks: white-circle, modal, baseten, openrouter, lovable
- Team lead: @pranay5255
- Branch of the public fork that holds the final code: ft-meta

## What changed and why

Using the exact same frozen 275-task / 61-family SolBaxBench splits (`184` train / `43` 10-family val / `48` untouched 18-family mainnet-incident held-out) and strict Security Firewall (zero `SecurityProperties.t.sol` or `ReferenceSecure.sol` in training) as our `ft-gemma` branch, we post-trained `meta-models/Muse-Glimmer-30B` (29.78B dense) from scratch with Halo on Modal `B200:4` / `B200:8`. We locked `reasoning_effort=low` via `solbaxbench/configs/templates/muse-glimmer-low-offline.jinja` (`100.0%` byte-for-byte trainer/serving parity, cutting base truncation from `52.4%` to `0.0%`), ran 2-round FullFT Offline GRPO (`loss_type=grpo`, `bce=2.0`, `kl_beta=0.08`, `lr=6e-7 -> 5e-7` tuned for dense KL stability) with gated Foundry `Functional.t.sol` + White Circle 17-policy TI-2 rewards, and ran controlled direct and post-GRPO FullFT Anchored SDPO arms (`B200:8`, White Circle multi-set idioms + `muse-spark-1.3` surgical critiques/verified peers) to contrast Dense reasoning vs. MoE non-thinking KL dynamics.

## Result

Evaluated on 18 strictly untouched real-world mainnet-incident families (`solbaxbench/data/final/heldout.jsonl`, 48 tasks × 3 seeds = 144 samples, `T=0.6`, `top_p=0.95`, `reasoning_effort=low`, `max_tokens=8192`, `1× H200` vLLM `--reasoning-parser muse_glimmer` + offline Foundry `solc 0.8.24`):

- **Pre-Locked Winner (`mg_grpo_r2`, `pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2`):** `sec_pass@1` **38.19% ± 5.24%** vs. **31.25% ± 5.51%** base (**+6.94 pp**, closing 33.3% of the gap to frontier `muse-spark-1.3` at `52.08%`); `func_pass@1` **44.44%** vs. 36.11% (**+8.33 pp**); `compile_rate` **79.86%** vs. 77.08% (+2.78 pp); `sec|func` **86.07%**.
- **GRPO R2 → Anchored WC+Spark SDPO (`mg_wc_spark_anchored`):** `32.64% ± 3.18%` (+1.39 pp, `86.91%` `sec|func`).
- **Direct Anchored WC+Spark SDPO (`mg_sdpo_direct_wc_spark`, skips GRPO):** `30.56% ± 6.70%` (-0.69 pp; highest compile `83.33%`).
- **Round 1 FullFT GRPO (`mg_grpo_r1`, early dense KL transient):** `25.69% ± 2.41%` (-5.56 pp).
- **10-Family Validation (`43` tasks × 3 seeds = `129` samples):** Base `60.47%` → `mg_grpo_r1` `49.61%` → `mg_grpo_r2` **62.02% ± 1.34%** (`+1.55 pp` vs base, `+12.40 pp` vs R1); `mg_sdpo_direct_wc_spark` `54.26%`; `mg_wc_spark_anchored` `52.71%`.

## How to reproduce

```bash
python solbaxbench/scripts/judge_eval_solbaxbench.py \
  --model pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2 \
  --base-url http://127.0.0.1:8000 \
  --dataset solbaxbench/data/final/heldout.jsonl \
  --tasks-root solbaxbench/extensions/realworld/tasks \
  --seeds 0,1,2 \
  --output-dir eval_results/judge_run \
  --report_to=none
```

Requires `1× H200` (vLLM serving with `--reasoning-parser muse_glimmer --chat-template solbaxbench/configs/templates/muse-glimmer-low-offline.jinja`) + CPU offline Foundry (`solc 0.8.24`), ~8 minutes per 3-seed evaluation.

## What it builds on

- https://github.com/whitecircle/halo
- https://huggingface.co/meta-models/Muse-Glimmer-30B

## Limits

Dense 30B FullFT is ~3–4× more sensitive to initial GRPO learning rate than sparse MoE Gemma 4 (`positive/kl_mean` spiked to `5.55` at `lr=2e-6` vs `0.155` on Gemma 4; stabilized to `<= 0.164` at `lr=5e-7` in R2). Full-turn offline SDPO over `to=self` reasoning tokens suffers Hindsight-Reasoning Mismatch (`sft_loss` doubles `0.11 -> 0.22` even at `reference_kl <= 0.05`), pointing to Answer-Only SDPO token masking on `to=user` code tokens as the next improvement.

## Acknowledgment

- Rules read and accepted by: @pranay5255, 2026-12-09
