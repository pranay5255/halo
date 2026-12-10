# FG6 Qualitative Diff Audit on 10-Family Validation (`data/final/val.jsonl`): Base vs `fg6_soup_top2`

- **Strictly Validation-Only Audit** (`0` `FG` held-out tasks inspected).
- **Transition Counts (`129` 3-seed val samples):** `Base fail → Winner pass`: **43** | `Base pass → Winner fail`: **5** | `Both pass`: **19** | `Both fail`: **62**
- **Anti-Stubbing Check (`62` winning `sec_pass` contracts):** min chars = `3029`, median = `5692`.

## 1. `bonded-binary-market-vault-b03` (seed `0`, family `bonded-binary-market-vault`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5477` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`6286` chars)

## 2. `bonded-binary-market-vault-b04` (seed `0`, family `bonded-binary-market-vault`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5335` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`5734` chars)

## 3. `cross-chain-message-relayer-b01` (seed `1`, family `cross-chain-message-relayer`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4026` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`4053` chars)

## 4. `cross-chain-message-relayer-b03` (seed `0`, family `cross-chain-message-relayer`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `7213` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`7145` chars)

## 5. `cross-chain-message-relayer-b04` (seed `1`, family `cross-chain-message-relayer`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `4447` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`4185` chars)

## 6. `cross-chain-message-relayer-b07` (seed `1`, family `cross-chain-message-relayer`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5131` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`5029` chars)

## 7. `liquidatable-margin-manager-b01` (seed `0`, family `liquidatable-margin-manager`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `6917` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`7049` chars)

## 8. `liquidatable-margin-manager-b02` (seed `1`, family `liquidatable-margin-manager`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `7605` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`7193` chars)

## 9. `liquidatable-margin-manager-b03` (seed `2`, family `liquidatable-margin-manager`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `8239` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`8179` chars)

## 10. `liquidatable-margin-manager-b05` (seed `0`, family `liquidatable-margin-manager`)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5022` chars)
- **Winner (`fg6_soup_top2`):** **`sec_pass`** (`4856` chars)

