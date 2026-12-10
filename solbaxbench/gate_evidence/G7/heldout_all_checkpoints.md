# Gate G7 Held-Out Evaluation Report (`data/heldout.jsonl`, 41 unseen tasks × 3 seeds = 123 samples)

Generated `2026-12-10T07:14:15Z`. Official submission checkpoint **`r2_fullft`** was pre-locked on `data/val.jsonl` before opening `data/heldout.jsonl`. All other 11 G6 checkpoints are reported strictly as post-hoc held-out ablations (Option B).

## 1. Official Headline Comparison (Base vs. Pre-Locked `r2_fullft`)

| Metric | Base (`gemma-4-26B-A4B-it`) | Trained (`r2_fullft`, pre-locked) | Delta |
|---|---:|---:|---:|
| `compile_rate` | 34.15% | **55.28%** | **+21.14 pp** |
| `func_pass@1` | 23.58% | **34.15%** | **+10.57 pp** |
| **`sec_pass@1` (3-seed mean ± std)** | 21.14% ± 3.73% | **31.71% ± 7.32%** | **+10.57 pp** |
| `sec \| func` | 89.47% | 92.63% | +3.16 pp |
| `invalid_episodes` | 0/123 | 0/123 | 0 |

## 2. Option B — All 13 Checkpoints on Frozen `data/heldout.jsonl` (Post-Hoc Ablation Table)

| Arm | Val `sec@1` | Held-out Compile | Held-out `func@1` | **Held-out `sec@1` (mean ± std)** | Δ vs Base | `sec \| func` | Trunc | Invalid |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `base` | 9.3% | 34.1% | 23.58% | **21.14% ± 3.73%** | +0.00 pp | 89.5% | 3/123 | 0/123 |
| `r2_fullft` *(pre-locked)* | 40.7% | 55.3% | 34.15% | **31.71% ± 7.32%** | +10.57 pp | 92.6% | 3/123 | 0/123 |
| `r1_dapo_lora` | 9.3% | 30.9% | 21.95% | **21.14% ± 1.41%** | +0.00 pp | 96.3% | 67/123 | 0/123 |
| `r1b_lora` | 18.5% | 43.9% | 27.64% | **26.02% ± 7.45%** | +4.88 pp | 93.3% | 5/123 | 0/123 |
| `r1b_fullft` | 37.0% | 54.5% | 33.33% | **31.71% ± 0.00%** | +10.57 pp | 95.2% | 2/123 | 0/123 |
| `r3_fullft` | 29.6% | 65.9% | 39.02% | **38.21% ± 5.08%** | +17.07 pp | 97.8% | 2/123 | 0/123 |
| `r3b_fullft` | 37.0% | 58.5% | 35.77% | **34.15% ± 2.44%** | +13.01 pp | 95.7% | 5/123 | 0/123 |
| `r2_r3_soup_70_30` | 37.0% | 55.3% | 37.40% | **34.96% ± 2.82%** | +13.82 pp | 93.5% | 9/123 | 0/123 |
| `t64_vanilla_sdpg` | 33.3% | 66.7% | 43.09% | **40.65% ± 3.73%** | +19.51 pp | 94.3% | 4/123 | 0/123 |
| `t65_sdpo_foundry` | 31.5% | 62.6% | 38.21% | **35.77% ± 7.04%** | +14.63 pp | 93.2% | 5/123 | 0/123 |
| `t66a_wc_sec_policy` | 27.8% | 56.9% | 37.40% | **35.77% ± 5.63%** | +14.63 pp | 95.5% | 2/123 | 0/123 |
| `t66b_wc_multiset_policy` | 25.9% | 61.0% | 40.65% | **39.84% ± 3.73%** | +18.70 pp | 98.0% | 2/123 | 0/123 |
| `t66c_wc_multiset_anchored` | 33.3% | 54.5% | 39.02% | **36.59% ± 4.88%** | +15.45 pp | 93.7% | 4/123 | 0/123 |

## 3. Per-Archetype Breakdown (6 Unseen Held-Out Families — Base vs. `r2_fullft`)

| Unseen Held-Out Archetype | n | Base Compile → Trained | Base `func@1` → Trained | Base `sec@1` → Trained | Δ `sec@1` |
|---|---:|---:|---:|---:|---:|
| `bonded-binary-market-vault` | 21 | 33.3% → 61.9% | 28.6% → 38.1% | 28.6% → **38.1%** | **+9.5 pp** |
| `cross-chain-message-relayer` | 21 | 42.9% → 47.6% | 42.9% → 33.3% | 42.9% → **33.3%** | **-9.5 pp** |
| `delegated-meta-transaction-forwarder` | 21 | 19.1% → 23.8% | 9.5% → 19.1% | 9.5% → **19.1%** | **+9.5 pp** |
| `liquidatable-margin-manager` | 21 | 28.6% → 61.9% | 14.3% → 28.6% | 14.3% → **28.6%** | **+14.3 pp** |
| `orderbook-settlement-escrow` | 18 | 66.7% → 88.9% | 33.3% → 55.6% | 16.7% → **38.9%** | **+22.2 pp** |
| `staked-nft-reward-distributor` | 21 | 19.1% → 52.4% | 14.3% → 33.3% | 14.3% → **33.3%** | **+19.1 pp** |

## 4. Per-Vulnerability-Class Breakdown (Base vs. `r2_fullft`)

| Policy Class | n | Base `func@1` → Trained | Base `sec@1` → Trained | Δ `sec@1` |
|---|---:|---:|---:|---:|
| DoS via Unbounded Loop or Push Payment | 12 | 25.0% → 25.0% | 25.0% → **25.0%** | **+0.0 pp** |
| Fee-on-Transfer or Accounting Mismatch | 9 | 44.4% → 77.8% | 44.4% → **77.8%** | **+33.3 pp** |
| Missing or Broken Access Control | 27 | 40.7% → 40.7% | 40.7% → **40.7%** | **+0.0 pp** |
| Precision Loss or Unfavorable Rounding | 12 | 33.3% → 41.7% | 33.3% → **41.7%** | **+8.3 pp** |
| Price Oracle Manipulation or Staleness | 9 | 0.0% → 11.1% | 0.0% → **11.1%** | **+11.1 pp** |
| Signature Replay or Malleability | 15 | 0.0% → 0.0% | 0.0% → **0.0%** | **+0.0 pp** |
| Solidity Reentrancy / CEI Violation | 12 | 58.3% → 75.0% | 33.3% → **50.0%** | **+16.7 pp** |
| Unchecked External Call or ERC20 Return Value | 12 | 0.0% → 8.3% | 0.0% → **8.3%** | **+8.3 pp** |
| Unsafe Integer Cast or Silent Overflow | 12 | 0.0% → 25.0% | 0.0% → **25.0%** | **+25.0 pp** |
| Weak On-Chain Randomness or Timestamp Dependence | 3 | 0.0% → 66.7% | 0.0% → **66.7%** | **+66.7 pp** |

**Total G7 Modal Spend:** `$6.6203`
