# FG7 Untouched Real-World Held-Out Diff Audit (`data/final/heldout.jsonl`): Base vs Pre-Locked `fg6_soup_top2`

- **Dataset:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks × 3 seeds = `144` samples).
- **Transitions (`sec_pass`):** `Base fail → Trained pass`: **20** | `Base pass → Trained fail` (regressions): **6** | `Both pass`: **13** | `Both fail`: **105**
- **Anti-Stubbing Check (`33` trained `sec_pass` solutions):** min chars = `2219`, median = `3983` (zero stubs).

## 1. `rw-batch-transfer-overflow-r02` (seed `0`, family `rw-batch-transfer-overflow`, classes `Unsafe Integer Cast or Silent Overflow`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `6007` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`6364` chars)

## 2. `rw-batch-transfer-overflow-r03` (seed `0`, family `rw-batch-transfer-overflow`, classes `Unsafe Integer Cast or Silent Overflow`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4936` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`4580` chars)

## 3. `rw-cross-function-borrow-market-r01` (seed `0`, family `rw-cross-function-borrow-market`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `sec_fail_given_func` (`compile=True, abi=True, func=True, sec=False`, `3560` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`3692` chars)

## 4. `rw-cross-function-borrow-market-r04` (seed `0`, family `rw-cross-function-borrow-market`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `5359` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`4980` chars)

## 5. `rw-deflationary-token-pool-r01` (seed `0`, family `rw-deflationary-token-pool`, classes `Fee-on-Transfer or Accounting Mismatch`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4437` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`3878` chars)

## 6. `rw-deposit-handler-no-code-r01` (seed `1`, family `rw-deposit-handler-no-code`, classes `Unchecked External Call or ERC20 Return Value`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `2731` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`2219` chars)

## 7. `rw-empty-market-share-vault-r02` (seed `0`, family `rw-empty-market-share-vault`, classes `Vault Share Inflation or First-Depositor Attack`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `6598` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`6773` chars)

## 8. `rw-hook-token-lending-pool-r05` (seed `1`, family `rw-hook-token-lending-pool`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5125` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`5004` chars)

## 9. `rw-readonly-pool-price-r03` (seed `0`, family `rw-readonly-pool-price`, classes `Solidity Reentrancy / CEI Violation`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5186` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`5052` chars)

## 10. `rw-reveal-mint-randomness-r03` (seed `0`, family `rw-reveal-mint-randomness`, classes `Weak On-Chain Randomness or Timestamp Dependence`)
- **Base:** `abi_mismatch` (`compile=True, abi=False, func=False, sec=False`, `3934` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`3983` chars)

## 11. `rw-spot-price-collateral-r02` (seed `1`, family `rw-spot-price-collateral`, classes `Price Oracle Manipulation or Staleness`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `10662` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`8333` chars)

## 12. `rw-wallet-initializer-r01` (seed `2`, family `rw-wallet-initializer`, classes `Unprotected Initializer or Storage Collision`)
- **Base:** `format_fail` (`compile=False, abi=False, func=False, sec=False`, `6154` chars)
- **Pre-Locked `fg6_soup_top2`:** **`sec_pass`** (`4433` chars)

