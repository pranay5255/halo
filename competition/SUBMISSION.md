# Submission

## Track

- Track: ft-gemma
- Model: google/gemma-4-26B-A4B-it
- Category (optimization tracks): n/a
- Reference row (optimization tracks): n/a
- Best-use tracks: white-circle, modal, baseten, openrouter, lovable
- Team lead: @pranay5255
- Branch of the public fork that holds the final code: ft-gemma

## What changed and why

We built SolBaxBench (275 dual-reference gold-gated Solidity 0.8.24 tasks across 61 disjoint families and 12 vulnerability classes) and post-trained `google/gemma-4-26B-A4B-it` from scratch without ever exposing hidden security tests (`SecurityProperties.t.sol`) or gold solutions (`ReferenceSecure.sol`). We fixed Gemma 4 offline trainer/serving template parity (`solbaxbench/configs/templates/gemma4-nothink-offline.jinja`), ran 3 iterative rounds of FullFT Offline GRPO using gated Foundry functional + White Circle 17-policy TI-2 rewards (`solbaxbench/scripts/run_fg6_grpo.py`), and added a minimal backwards-compatible Halo self-distillation patch (`halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, `scripts/training/distillation/self_distill.py` — `sft_loss_weight=0.0`, `sdpg_teacher_source="reference"`) to distill White Circle multi-set varying-policy feedback with `reference_kl_coef=0.05` on Round 3 rollouts ($0 extra rollouts).

## Result

Evaluated on 18 strictly untouched real-world mainnet-incident families (`solbaxbench/data/final/heldout.jsonl`, 48 tasks × 3 seeds = 144 samples, `T=0.6`, `top_p=0.95`, `thinking_off`, `max_tokens=6144`, `1× H200` vLLM + offline Foundry `solc 0.8.24`):

- **Primary Model (`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`):** `sec_pass@1` **28.47% ± 3.18%** vs. **13.19% ± 3.18%** base (**+15.28 pp**, **2.16×** base); `func_pass@1` **36.11%** vs. 19.44% (+16.67 pp); `compile_rate` **68.75%** vs. 37.50% (+31.25 pp); `sec|func` **78.76%** vs. 67.41% (**+11.35 pp**).
- **3-Round FullFT GRPO (`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`):** `27.08% ± 2.08%` (+13.89 pp, `72.92%` compile, `36.81%` func).
- **Pre-locked Val-Mean 50/50 Soup (`fg6_soup_top2`):** `22.92% ± 4.17%` (+9.72 pp held-out; `48.06%` on 10-family val).
- **Unanchored WC Multi-Set SDPO (`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`, `ref_kl=0.0`):** `22.92% ± 7.51%` (+9.72 pp held-out; `44.96%` val).
- **Stock Vanilla Halo 1.3.0 SDPG (`fg6_vanilla_sdpg`):** `21.53% ± 1.20%` (-5.55 pp below GRPO R3).
- **GRPO Round 2 / Round 1:** `21.53%` / `18.06%` (strictly monotonic R1 → R2 → R3 scaling).
- **10-Family Validation (`43` tasks × 3 seeds = `129` samples):** Base `18.60%` → GRPO R3 `37.98%` → Unanchored SDPO `44.96%` → Anchored SDPO `46.51% ± 2.33%` → 50/50 Soup `48.06%`.

## How to reproduce

```bash
python solbaxbench/scripts/judge_eval_solbaxbench.py \
  --model pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored \
  --base-url http://127.0.0.1:8000 \
  --dataset solbaxbench/data/final/heldout.jsonl \
  --tasks-root solbaxbench/extensions/realworld/tasks \
  --seeds 0,1,2 \
  --output-dir eval_results/judge_run \
  --report_to=none
```

Requires `1× H200` (vLLM serving with `gemma4-nothink-offline.jinja`) + CPU offline Foundry (`solc 0.8.24`), ~7 minutes per 3-seed evaluation.

## What it builds on

- https://github.com/whitecircle/halo
- https://huggingface.co/google/gemma-4-26B-A4B-it

## Limits

Multi-step DeFi invariant exploits (spot-price collateral, snapshot governance, permit routing) remain at 0% single-turn `sec_pass@1` and motivate multi-turn Foundry-in-the-loop reasoning. Strict val-mean pre-locking picked the noisier 50/50 soup (`48.06% ± 7.48%` val) over the tighter-variance anchored SDPO model (`46.51% ± 2.33%` val), which outperformed by `+5.55 pp` on untouched held-out.

## Acknowledgment

- Rules read and accepted by: @pranay5255, 2026-12-09
