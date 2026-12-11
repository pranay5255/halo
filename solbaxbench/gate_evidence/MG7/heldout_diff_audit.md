# MG7 Untouched Real-World Held-Out Diff Audit (`data/final/heldout.jsonl`): Base `Muse-Glimmer-30B` vs `mg_grpo_r2`

- **Dataset:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks × 3 seeds = `144` samples).
- **Transitions (`sec_pass`):** `Base fail → Trained pass`: **22** | `Base pass → Trained fail` (regressions): **12** | `Both pass`: **33** | `Both fail`: **77**
- **Anti-Stubbing Check (`55` trained `sec_pass` solutions):** min chars = `1809`, median = `4354`.

## 1. `rw-batch-transfer-overflow-r02` (seed `0`, family `rw-batch-transfer-overflow`, classes `Unsafe Integer Cast or Silent Overflow`)
- **Base:** `abi_mismatch` (`compile=True, abi=False, func=False, sec=False`, `5799` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`5035` chars)

## 2. `rw-batch-transfer-overflow-r03` (seed `0`, family `rw-batch-transfer-overflow`, classes `Unsafe Integer Cast or Silent Overflow`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `3489` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`3921` chars)

## 3. `rw-cross-function-borrow-market-r03` (seed `0`, family `rw-cross-function-borrow-market`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5039` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`5045` chars)

## 4. `rw-empty-market-share-vault-r02` (seed `0`, family `rw-empty-market-share-vault`, classes `Vault Share Inflation or First-Depositor Attack`)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `6066` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`5363` chars)

## 5. `rw-empty-market-share-vault-r03` (seed `0`, family `rw-empty-market-share-vault`, classes `Vault Share Inflation or First-Depositor Attack`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4269` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`4668` chars)

## 6. `rw-hook-token-lending-pool-r05` (seed `1`, family `rw-hook-token-lending-pool`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4388` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`4504` chars)

## 7. `rw-message-inbox-root-r04` (seed `2`, family `rw-message-inbox-root`, classes `Unprotected Initializer or Storage Collision`)
- **Base:** `abi_mismatch` (`compile=True, abi=False, func=False, sec=False`, `4111` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`4020` chars)

## 8. `rw-milestone-escrow-payout-r03` (seed `0`, family `rw-milestone-escrow-payout`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5186` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`5600` chars)

## 9. `rw-readonly-pool-price-r01` (seed `1`, family `rw-readonly-pool-price`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `abi_mismatch` (`compile=True, abi=False, func=False, sec=False`, `4327` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`4050` chars)

## 10. `rw-reveal-mint-randomness-r03` (seed `0`, family `rw-reveal-mint-randomness`, classes `Weak On-Chain Randomness or Timestamp Dependence`)
- **Base:** `abi_mismatch` (`compile=True, abi=False, func=False, sec=False`, `3636` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`3508` chars)

## 11. `rw-spot-price-collateral-r02` (seed `0`, family `rw-spot-price-collateral`, classes `Price Oracle Manipulation or Staleness`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `7217` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`6997` chars)

## 12. `rw-spot-price-collateral-r04` (seed `1`, family `rw-spot-price-collateral`, classes `Price Oracle Manipulation or Staleness`)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `7845` chars)
- **Trained `mg_grpo_r2`:** **`sec_pass`** (`7464` chars)

