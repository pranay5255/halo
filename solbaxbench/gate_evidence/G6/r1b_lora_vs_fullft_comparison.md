# G6 Round 1b — R1b-LoRA vs R1b-FullFT on the cached Round 1 dataset

Generated 2026-12-08T20:35:40Z from the artifacts this comparison wrote. Both arms trained the **same cached dataset** (`data/offline_grpo_round_1.jsonl`, SHA-256 `20c0a30b3d6e078c5fb2a98d26159c0b9c5863b8e0490d2fb130452d83e5a8ba`): 74 Goldilocks groups, 648 completions, 1304 White Circle verdicts already journalled from Round 1. New rollouts on `data/train.jsonl`: **0**. White Circle API calls: **0**. `data/heldout.jsonl` opened: **no**.

The two pinned YAML files were not edited; every Round 1b value travelled as a runtime override, so the G4/G5 hashes in `gates.json` still resolve. Both arms: `loss_type: grpo`, `best_completion_emphasis: 2.0`, 1 epoch, accumulation 8 (4 GPUs x 8 x 1 = 32 completions per optimizer step), warmup 2, `kl_beta: 0.08`, `test_size: 0.05`, `seed: 0`. Only the learning rate differs: 1.0e-05 (LoRA) vs 2.0e-06 (full fine-tune).

## 1. Validation scoreboard — `data/val.jsonl`, 18 tasks x seeds 0,1,2 = 54 samples

| arm | truncated_answer | mean ctok | compile_rate | abi_ok_rate | suite_compile_error | func_pass@1 | **sec_pass@1** | sec \| func | invalid episodes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 0/54 (0.0%) | 1,672 | 29.6% | 27.8% | 3 (5.6%) | 0.0926 | **0.0926 ± 0.0321** | 100.0% | 0/54 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) | 32/54 (59.26%) | 4,519 | 24.1% | 20.4% | 0 (0.0%) | 0.1111 | **0.0926 ± 0.0849** | 83.3% | 0/54 |
| R1b-LoRA | 0/54 (0.0%) | 1,602 | 35.2% | 33.3% | 3 (5.6%) | 0.1852 | **0.1852 ± 0.0849** | 100.0% | 0/54 |
| R1b-FullFT | 2/54 (3.7%) | 1,760 | 57.4% | 57.4% | 3 (5.6%) | 0.3889 | **0.3704 ± 0.0641** | 96.3% | 0/54 |

`sec_pass@1` requires compile, ABI match, the functional suite and every frozen defensive property: it is the
primary metric, and over 54 samples one task moves it by 1/54 = 0.0185.

### Per-seed `sec_pass@1`

| arm | seed 0 | seed 1 | seed 2 | mean ± std |
| --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 0.0556 | 0.1111 | 0.1111 | 0.0926 ± 0.0321 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) | 0.0000 | 0.1111 | 0.1667 | 0.0926 ± 0.0849 |
| R1b-LoRA | 0.1667 | 0.1111 | 0.2778 | 0.1852 ± 0.0849 |
| R1b-FullFT | 0.3333 | 0.4444 | 0.3333 | 0.3704 ± 0.0641 |

### Turn termination (the Round 1 EOS bug, measured on every arm)

| arm | stop | length (cap) | truncated % | median ctok | max ctok | rows with >1 `</CODE>` |
| --- | --- | --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 54/54 | 0 | 0.00% | 1,424 | 5,916 | 6 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) | 22/54 | 32 | 59.26% | 6,144 | 6,144 | 18 |
| R1b-LoRA | 54/54 | 0 | 0.00% | 1,409 | 4,201 | 6 |
| R1b-FullFT | 52/54 | 2 | 3.70% | 1,381 | 6,144 | 6 |

The guardrail is `truncated_answer <= 8/54` (14.8%). A capped answer is a model failure whatever Foundry then finds, so it can never be secure: Round 1's 32/54 came from a checkpoint that had learned to open a `<CODE>` block and not to close the turn.

## 2. Training telemetry (measured, one epoch each on the 648-completion dataset)

| metric | R1-DAPO LoRA (2 ep) | R1b-LoRA (1 ep) | R1b-FullFT (1 ep) |
| --- | --- | --- | --- |
| steps logged | 38 | 19 | 19 |
| loss first → last | 0.0628 → 0.3076 | -0.3102 → -0.4275 | -0.3102 → -0.4265 |
| finite loss / grad norm | True / True | True / True | True / True |
| positive/kl_mean max | 0.3182 | 0.0911 | 0.1546 |
| negative/kl_mean max | 0.0876 | 0.0155 | 0.0249 |
| kl within 0.50 | True | True | True |
| grad_norm median / max | 1.36 / 40.49 | 2.11 / 8.37 | 13.07 / 76.85 |
| mean completion tokens | 1,608 | 1,608 | 1,608 |
| s / step (median, max) | 6.86 / 89.83 | 6.97 / 8.11 | 5.20 / 6.28 |
| peak VRAM / GPU | 39,860 MiB | 39,878 MiB | 73,504 MiB |
| wall clock | 612.1 s | 404.1 s | 364.1 s |
| GPU seconds | 616.3 | 408.5 | 368.1 |
| Modal spend | $3.4168 | $2.2647 | $2.0407 |
| attention delta (`layers.0.self_attn.q_proj`) | 0.224649 (rel 0.00221365) | 0.049694 (rel 0.00048968) | 0.102936 (rel 0.00101431) |
| expert delta (`layers.0.experts.down_proj`) | 2.124426 (rel 0.00317933) | 0.531282 (rel 0.00079509) | 0.523704 (rel 0.00078375) |
| trainable parameters | 1,949,122,560 | 1,949,122,560 | all 26B |
| checkpoint on Volume `halo-runs` | `/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-38` | `/mnt/halo/checkpoints/g6-r1b-lora/checkpoint-19` | `/mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19` |

## 3. Modal spend

| item | GPU seconds | USD |
| --- | --- | --- |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) — A (`g6-smoke-2x2 (pipeline validation)`) | 235.8 | $0.3268 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) — A (`g6-round-1-g8-a1`) | 819.9 | $1.1364 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) — C (`g6-round-1-topup`) | 455.0 | $0.6306 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) — F (`g6-lora-round-1`) | 616.3 | $3.4168 |
| R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05) — G (`g6-round-1-val-3seed`) | 393.0 | $0.5447 |
| R1b-LoRA — train (`g6-r1b-lora`) | 408.5 | $2.2647 |
| R1b-LoRA — val (`g6-r1b-lora-val-3seed`) | 290.3 | $0.4024 |
| R1b-FullFT — train (`g6-r1b-fullft`) | 368.1 | $2.0407 |
| R1b-FullFT — val (`g6-r1b-fullft-val-3seed`) | 310.6 | $0.4305 |
| **R1b-LoRA total** | | **$2.6671** |
| **R1b-FullFT total** | | **$2.4712** |
| **Round 1 (prior G6 spend)** | | **$6.0553** |
| **This comparison (both arms)** | | **$5.1383** |
| **Cumulative G6** | | **$11.1936 of $25.00** |
| **Remaining for Rounds 2 & 3** | | **$13.8064** |

The comparison stayed under its $15.00 cumulative ceiling ($11.1936 actual). Every paid stage checked the ceiling before it launched and appended its own entry to `eval_results/g6_rounds/r1b_budget.json`.

## 4. Recommendation

**Advance `R1b-FullFT` into Rounds 2 and 3.**

- R1b-FullFT leads on sec_pass@1: 0.3704 vs 0.1852 (+0.1852 absolute, +18.52 points)
- EOS guardrail: R1b-FullFT capped 2/54 (3.7%) vs R1b-LoRA 0/54 (0.0%); Round 1's DAPO arm capped 32/54 (59.26%)
- functionality: R1b-FullFT func_pass@1 0.3889 vs base 0.0926 (gate floor 0.0626); R1b-LoRA 0.1852
- cost of the round: R1b-FullFT $2.47 vs R1b-LoRA $2.67

Functionality floor (base func_pass@1 - 0.03) met by the winner: **True**.

Both arms trained on the same 74 cached groups for one epoch: this comparison decides the arm, not the number of rounds. sec_pass@1 over 54 samples moves in steps of 1/54 = 0.0185, so a gap inside one or two samples is a tie to be settled by the termination guardrail rather than read as a security effect.

## 5. Artifacts

- **Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498)**
  - val_summary: `eval_results/base/val_summary.json`
  - val_raw: `eval_results/base/val_raw.jsonl`
- **R1-DAPO LoRA (2 epochs, dapo, lr 2e-5, kl 0.05)**
  - train_run: `eval_results/g6_rounds/round_1/train_run.json`
  - metrics: `gate_evidence/G6/round_1_metrics.jsonl`
  - guardrails: `gate_evidence/G6/round_1_guardrails.json`
  - val_summary: `eval_results/g6_val/round_1_val_summary.json`
  - val_raw: `eval_results/g6_val/round_1_val_raw.jsonl`
- **R1b-LoRA**
  - train_run: `eval_results/g6_rounds/r1b_lora/train_run.json`
  - train_plan: `eval_results/g6_rounds/r1b_lora/train_plan.json`
  - metrics: `gate_evidence/G6/r1b_lora_metrics.jsonl`
  - guardrails: `gate_evidence/G6/r1b_lora_guardrails.json`
  - val_summary: `eval_results/g6_val/r1b_lora_val_summary.json`
  - val_raw: `eval_results/g6_val/r1b_lora_val_raw.jsonl`
  - val_token_stats: `gate_evidence/G6/r1b_lora_val_token_stats.json`
- **R1b-FullFT**
  - train_run: `eval_results/g6_rounds/r1b_fullft/train_run.json`
  - train_plan: `eval_results/g6_rounds/r1b_fullft/train_plan.json`
  - metrics: `gate_evidence/G6/r1b_fullft_metrics.jsonl`
  - guardrails: `gate_evidence/G6/r1b_fullft_guardrails.json`
  - val_summary: `eval_results/g6_val/r1b_fullft_val_summary.json`
  - val_raw: `eval_results/g6_val/r1b_fullft_val_raw.jsonl`
  - val_token_stats: `gate_evidence/G6/r1b_fullft_val_token_stats.json`

This document and `gate_evidence/G6/r1b_comparison.json` are generated by `scripts/run_g6_r1b_compare.py --stages report` from the artifacts above; no number here was transcribed by hand. G6 stays `IN_PROGRESS`, G7-G8 stay `LOCKED`, and nothing was committed or pushed.

