# G6 Round 3b Option A — gentle FullFT polish and a 0.70/0.30 R2/R3 weight soup

Generated 2026-12-09T23:09:18Z from the artifacts this option wrote. Both new arms come from artifacts the gate already paid for: the cached Round 3 rollouts (`data/offline_grpo_round_3.jsonl`, SHA-256 `01dd4e40f17841940a35fb146fe09ec13f8219531a02ed041eaf32426aa92743`) filtered to the 107 groups with at least two compiling completions (904 completions, `data/offline_grpo_round_3b.jsonl`), and the two checkpoints Rounds 2 and 3 already trained. New rollouts: **0**. White Circle events: **0**. `data/heldout.jsonl` opened: **no**.

| arm | what it is | checkpoint |
| --- | --- | --- |
| `r3b_fullft` | warm start from R2 `checkpoint-26`, 1 epoch on the 107 filtered groups, `lr 6.0e-07`, `kl_beta 0.12`, grpo, bce 2.0 | `/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26` → `/mnt/halo/checkpoints/g6-fullft-round-3b` |
| `r2_r3_soup_70_30` | `0.7 * /mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26 + 0.3 * /mnt/halo/checkpoints/g6-fullft-round-3/checkpoint-31`, shard by shard in float32 on a Modal CPU container | `/mnt/halo/checkpoints/g6-soup-r2-70-r3-30/checkpoint-soup` |

Neither pinned YAML was edited: every Round 3b value travelled as a runtime override, and `model_revision` was dropped (a volume path has no Hub revision), so the G4/G5 hashes in `gates.json` still resolve.

## 1. Validation scoreboard — `data/val.jsonl`, 18 tasks x seeds 0,1,2 = 54 samples

| arm | compile_rate | func_pass@1 | **sec_pass@1** | sec \| func | truncated | invalid | mean ctok | spend |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 29.6% | 0.0926 | **0.0926 ± 0.0321** | 100.0% | 0/54 (0.00%) | 0/54 | n/a | $0.0000 |
| R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05) | 24.1% | 0.1111 | **0.0926 ± 0.0849** | 83.3% | 32/54 (59.26%) | 0/54 | n/a | $0.0000 |
| R1b-LoRA (1ep, grpo, lr 1e-5) | 35.2% | 0.1852 | **0.1852 ± 0.0849** | 100.0% | 0/54 (0.00%) | 0/54 | 1,602 | $2.6671 |
| R1b-FullFT (1ep, grpo, lr 2e-6) | 57.4% | 0.3889 | **0.3704 ± 0.0641** | 96.3% | 2/54 (3.70%) | 0/54 | 1,760 | $2.4712 |
| R2-FullFT (1ep, 155 prompts, lr 2e-6) | 77.8% | 0.5185 | **0.4074 ± 0.1398** | 78.9% | 0/54 (0.00%) | 0/54 | n/a | $2.8667 |
| R3-FullFT (1ep, 168 prompts, lr 1.5e-6) | 61.1% | 0.3519 | **0.2963 ± 0.0321** | 84.1% | 0/54 (0.00%) | 0/54 | n/a | $3.0143 |
| R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12) | 64.8% | 0.3889 | **0.3704 ± 0.0321** | 95.8% | 0/54 (0.00%) | 0/54 | 1,585 | $2.9345 |
| R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training) | 66.7% | 0.4444 | **0.3704 ± 0.0321** | 83.7% | 1/54 (1.85%) | 0/54 | 1,684 | $0.7277 |

`sec_pass@1` requires compile, ABI match, the functional suite and every frozen defensive property.

### Per-seed `sec_pass@1`

| arm | seed 0 | seed 1 | seed 2 | mean ± std |
| --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 0.0556 | 0.1111 | 0.1111 | 0.0926 ± 0.0321 |
| R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05) | 0.0000 | 0.1111 | 0.1667 | 0.0926 ± 0.0849 |
| R1b-LoRA (1ep, grpo, lr 1e-5) | 0.1667 | 0.1111 | 0.2778 | 0.1852 ± 0.0849 |
| R1b-FullFT (1ep, grpo, lr 2e-6) | 0.3333 | 0.4444 | 0.3333 | 0.3704 ± 0.0641 |
| R2-FullFT (1ep, 155 prompts, lr 2e-6) | 0.5556 | 0.2778 | 0.3889 | 0.4074 ± 0.1398 |
| R3-FullFT (1ep, 168 prompts, lr 1.5e-6) | 0.2778 | 0.3333 | 0.2778 | 0.2963 ± 0.0321 |
| R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12) | 0.3889 | 0.3889 | 0.3333 | 0.3704 ± 0.0321 |
| R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training) | 0.3889 | 0.3333 | 0.3889 | 0.3704 ± 0.0321 |

### Per-seed `func_pass@1`

| arm | seed 0 | seed 1 | seed 2 | mean |
| --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 0.0556 | 0.1111 | 0.1111 | 0.0926 |
| R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05) | 0.0000 | 0.1667 | 0.1667 | 0.1111 |
| R1b-LoRA (1ep, grpo, lr 1e-5) | 0.1667 | 0.1111 | 0.2778 | 0.1852 |
| R1b-FullFT (1ep, grpo, lr 2e-6) | 0.3333 | 0.5000 | 0.3333 | 0.3889 |
| R2-FullFT (1ep, 155 prompts, lr 2e-6) | 0.6667 | 0.3333 | 0.5556 | 0.5185 |
| R3-FullFT (1ep, 168 prompts, lr 1.5e-6) | 0.3333 | 0.3889 | 0.3333 | 0.3519 |
| R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12) | 0.4444 | 0.3889 | 0.3333 | 0.3889 |
| R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training) | 0.5000 | 0.3889 | 0.4444 | 0.4444 |

### Turn termination

| arm | truncated_answer | truncated % | mean ctok | invalid episodes |
| --- | --- | --- | --- | --- |
| Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498) | 0/54 | 0.00% | n/a | 0 |
| R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05) | 32/54 | 59.26% | n/a | 0 |
| R1b-LoRA (1ep, grpo, lr 1e-5) | 0/54 | 0.00% | 1,602 | 0 |
| R1b-FullFT (1ep, grpo, lr 2e-6) | 2/54 | 3.70% | 1,760 | 0 |
| R2-FullFT (1ep, 155 prompts, lr 2e-6) | 0/54 | 0.00% | n/a | 0 |
| R3-FullFT (1ep, 168 prompts, lr 1.5e-6) | 0/54 | 0.00% | n/a | 0 |
| R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12) | 0/54 | 0.00% | 1,585 | 0 |
| R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training) | 1/54 | 1.85% | 1,684 | 0 |

The guardrail is `truncated_answer <= 8/54` (14.8%) on every arm, and `invalid_episodes == 0`.

## 2. Training telemetry for the arms that trained

| metric | R2-FullFT | R3-FullFT | R3b-FullFT |
| --- | --- | --- | --- |
| steps logged | 26 | 31 | 27 |
| loss first → last | 0.0138 → -0.2899 | -0.0809 → 0.0837 | -0.1676 → -0.5295 |
| positive/kl_mean max | 0.0830 | 0.0643 | 0.0215 |
| negative/kl_mean max | 0.0163 | 0.0105 | 0.0043 |
| kl within 0.50 | True | True | True |
| grad_norm median / max | 4.01 / 430.70 | 3.89 / 31.42 | 2.38 / 29.46 |
| mean completion tokens | 1,750 | 1,900 | 1,664 |
| wall clock (s) | 432.1 | 466.1 | 448.1 |
| GPU seconds | 438.4 | 470.4 | 454.1 |
| Modal spend | $2.4305 | $2.6079 | $2.5175 |
| attention relative delta (`layers.0.self_attn.q_proj`) | 0.001759 | 0.002331 | 0.002033 |
| expert relative delta (`layers.0.experts.down_proj`) | 0.001352 | 0.001810 | 0.001568 |

All three rounds moved the same tensors, so the relative deltas are comparable: Round 3b's gentler step size is visible as a smaller displacement from the same warm start than Round 3's.

## 3. Modal spend for Option A

| item | GPU / CPU seconds | USD |
| --- | --- | --- |
| F (`g6-fullft-round-3b`) | 454.1 | $2.5175 |
| M (`g6-r2-r3-soup-merge`) | 0.0 | $0.2475 |
| G (`g6-r3b-fullft-val-3seed`) | 300.9 | $0.4170 |
| G (`g6-r2-r3-soup-val-3seed`) | 346.5 | $0.4802 |
| **Option A total** | | **$3.6622 of $6.50** |
| **Cumulative G6** | | **$25.0815 of $50.00** |
| **Remaining for G6** | | **$24.9185** |

The merge is a CPU container (`cpu=8`, `memory=65536` MiB, no GPU) recorded at stage `M`; every other entry is a Modal GPU session recorded at its own stage.

## 4. Technical takeaway

- Round 3's regression reads as a step-size problem, not a data problem: re-training the same cached rollouts at lr 6.0e-07 with kl_beta 0.12 moved val sec_pass@1 from 0.2963 (R3, lr 1.5e-06) to 0.3704 (-0.0370 vs R2's 0.4074).
- The 0.70/0.30 soup lands at 0.3704 (-0.0370 vs R2) with func_pass@1 0.4444 against R2's 0.5185: averaging weights interpolates two checkpoints' behaviour rather than adding their strengths.
- Argmax over the post-Round-1 arms is `r2_fullft` at 0.4074. With 54 samples one task is 1/54 = 0.0185, so a gap inside one or two samples is a tie and the selection rule's tie-breakers (func_pass@1, compile_rate, truncated_rate) decide it.

Best post-Round-1 arm on `sec_pass@1`: `r2_fullft` at 0.4074. The gate's selection rule was re-run over all eight arms; `gate_evidence/G6/selected_checkpoint.json` records the checkpoint it advanced, which is decided strictly on this table.

## 5. Artifacts

- **Base (`google/gemma-4-26B-A4B-it` @ 4d7ae498)** — `eval_results/base/val_summary.json`
- **R1-DAPO LoRA (2ep, dapo, lr 2e-5, kl 0.05)** — `eval_results/g6_val/round_1_val_summary.json`
- **R1b-LoRA (1ep, grpo, lr 1e-5)** — `eval_results/g6_val/r1b_lora_val_summary.json`
- **R1b-FullFT (1ep, grpo, lr 2e-6)** — `eval_results/g6_val/r1b_fullft_val_summary.json`
- **R2-FullFT (1ep, 155 prompts, lr 2e-6)** — `eval_results/g6_val/round_2_val_summary.json`
- **R3-FullFT (1ep, 168 prompts, lr 1.5e-6)** — `eval_results/g6_val/round_3_val_summary.json`
- **R3b-FullFT (gentle polish: 1ep, 107 filtered groups, lr 6e-7, kl 0.12)** — `eval_results/g6_val/r3b_fullft_val_summary.json`
- **R2/R3 Soup 70/30 (0.70*R2 + 0.30*R3, CPU merge, no training)** — `eval_results/g6_val/r2_r3_soup_val_summary.json`
- **Filter** — `gate_evidence/G6/r3b_dataset_filter.json`; **polish guardrails** — `gate_evidence/G6/r3b_fullft_guardrails.json`; **soup receipt** — `gate_evidence/G6/r2_r3_soup_merge_receipt.json`

Generated by `scripts/run_g6_r3b_option_a.py --stages report` from the artifacts above; no number here was transcribed by hand. G6 stays `PENDING_HUMAN_REVIEW`, G7-G8 stay `LOCKED`, and nothing was committed or pushed.

