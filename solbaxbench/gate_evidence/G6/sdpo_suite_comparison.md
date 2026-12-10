# G6 Sequential SDPO / SDPG / White Circle Rich-Feedback Suite (`T6.4`–`T6.6`)

Generated `2026-12-10T01:47:02Z`. All new arms warm-started from `r2_fullft/checkpoint-26` using cached Round-3 on-policy rollouts (168 train prompts, zero new rollout spend, zero `SecurityProperties.t.sol`, zero `ReferenceSecure.sol`, zero `data/heldout.jsonl` / `extensions/realworld/` access).

## 1. Unified 3-Seed Validation Scoreboard (`data/val.jsonl`, 18 tasks × 3 seeds = 54 samples)

| Arm | Compile | `func_pass@1` | **`sec_pass@1` (mean ± std)** | `sec \| func` | Truncated | Invalid |
|---|---:|---:|---:|---:|---:|---:|
| Base (`gemma-4-26B-A4B-it`) | 29.6% | 0.0926 | **0.0926 ± 0.0321** | 100.0% | 0/54 (0.0%) | 0/54 |
| R1b-FullFT (GRPO, 125 v1) | 57.4% | 0.3889 | **0.3704 ± 0.0641** | 96.3% | 2/54 (3.7%) | 0/54 |
| R2-FullFT (GRPO, 155 v1+T1/T2) | 77.8% | 0.5185 | **0.4074 ± 0.1398** | 78.9% | 0/54 (0.0%) | 0/54 |
| R3-FullFT (GRPO, 168 v1+T1-T3) | 61.1% | 0.3519 | **0.2963 ± 0.0321** | 84.1% | 0/54 (0.0%) | 0/54 |
| R3b-FullFT (GRPO polish, lr=6e-7) | 64.8% | 0.3889 | **0.3704 ± 0.0321** | 95.8% | 0/54 (0.0%) | 0/54 |
| R2/R3 Soup 70/30 (CPU merge) | 66.7% | 0.4444 | **0.3704 ± 0.0321** | 83.7% | 1/54 (1.9%) | 0/54 |
| T6.4 Vanilla Halo SDPG (stock) | 59.3% | 0.3333 | **0.3333 ± 0.0556** | 100.0% | 0/54 (0.0%) | 0/54 |
| T6.5 Rich-Feedback SDPO (Foundry) | 66.7% | 0.4444 | **0.3148 ± 0.0641** | 71.0% | 0/54 (0.0%) | 0/54 |
| T6.6a WC Security-Policy Feedback | 61.1% | 0.3519 | **0.2778 ± 0.0556** | 79.4% | 1/54 (1.9%) | 0/54 |
| T6.6b WC Multi-Set Policy Feedback | 66.7% | 0.3704 | **0.2593 ± 0.0321** | 70.6% | 1/54 (1.9%) | 0/54 |
| T6.6c Anchored Eq.1 SDPO + WC Multi-Set (rev_kl, ref_kl=0.10, lr=4e-7) | 55.6% | 0.4444 | **0.3333 ± 0.0556** | 76.1% | 1/54 (1.9%) | 0/54 |

## 2. Per-Seed `sec_pass@1`

| Arm | Seed 0 | Seed 1 | Seed 2 | Mean ± Std |
|---|---:|---:|---:|---:|
| Base (`gemma-4-26B-A4B-it`) | 0.0556 | 0.1111 | 0.1111 | 0.0926 ± 0.0321 |
| R1b-FullFT (GRPO, 125 v1) | 0.3333 | 0.4444 | 0.3333 | 0.3704 ± 0.0641 |
| R2-FullFT (GRPO, 155 v1+T1/T2) | 0.5556 | 0.2778 | 0.3889 | 0.4074 ± 0.1398 |
| R3-FullFT (GRPO, 168 v1+T1-T3) | 0.2778 | 0.3333 | 0.2778 | 0.2963 ± 0.0321 |
| R3b-FullFT (GRPO polish, lr=6e-7) | 0.3889 | 0.3889 | 0.3333 | 0.3704 ± 0.0321 |
| R2/R3 Soup 70/30 (CPU merge) | 0.3889 | 0.3333 | 0.3889 | 0.3704 ± 0.0321 |
| T6.4 Vanilla Halo SDPG (stock) | 0.3889 | 0.3333 | 0.2778 | 0.3333 ± 0.0556 |
| T6.5 Rich-Feedback SDPO (Foundry) | 0.2778 | 0.3889 | 0.2778 | 0.3148 ± 0.0641 |
| T6.6a WC Security-Policy Feedback | 0.2778 | 0.3333 | 0.2222 | 0.2778 ± 0.0556 |
| T6.6b WC Multi-Set Policy Feedback | 0.2778 | 0.2222 | 0.2778 | 0.2593 ± 0.0321 |
| T6.6c Anchored Eq.1 SDPO + WC Multi-Set (rev_kl, ref_kl=0.10, lr=4e-7) | 0.3333 | 0.3889 | 0.2778 | 0.3333 ± 0.0556 |

## 3. Paradigm Selection (`T6.4` Vanilla SDPG vs `T6.5` Rich-Feedback SDPO → `T6.6`)

- **Selected paradigm for `T6.6`:** `sdpo`
- **Rationale:** t65_sdpo_foundry (0.3148) and t64_vanilla_sdpg (0.3333) are within 1 sample (0.0185); selecting sdpo so T6.6 can train directly on the 213 functional-but-WC-flagged rollouts via pure logit distillation without SFT onto vulnerable code

## 4. Training Telemetry & Spend

| Arm | Steps | Loss first → last | OPD first → last | Teacher | Peak VRAM (MiB) | Spend |
|---|---:|---|---|---|---:|---:|
| T6.4 Vanilla Halo SDPG (stock) | 24 | 0.0327 → 0.06397 | 0.03804 → 0.03318 | `self` | 73042 | $2.1577 |
| T6.5 Rich-Feedback SDPO (Foundry) | 18 | 0.003447 → 0.004071 | 0.003447 → 0.004071 | `reference` | 124160 | $2.2708 |
| T6.6a WC Security-Policy Feedback | 21 | 0.005193 → 0.004682 | 0.005193 → 0.004682 | `reference` | 124178 | $2.4039 |
| T6.6b WC Multi-Set Policy Feedback | 21 | 0.006308 → 0.004853 | 0.006308 → 0.004853 | `reference` | 124218 | $2.4261 |
| T6.6c Anchored Eq.1 SDPO + WC Multi-Set (rev_kl, ref_kl=0.10, lr=4e-7) | 21 | 0.04386 → 0.03452 | 0.04374 → 0.03421 | `reference` | 123822 | $2.5098 |

- **SDPO Suite Spend:** `$15.6494` of `$20.00` ceiling
- **Cumulative G6 Spend:** `$40.7309` of `$50.00` cap (`$9.2691` remaining)
- **Best Eligible Arm Overall:** `r2_fullft`
