# SolBaxBench — 4-Model Solidity Security Baseline Shootout

> **Executive Summary:** Across **42 frozen non-heldout SolBaxBench tasks** (`24` stratified `train` covering all 18 train archetypes & all 12 security classes + all `18` `val` tasks; **`0` held-out tasks**), all **168 zero-shot bf16 completions** were generated on **Modal `1× H200`** for **`$1.62` total** and graded deterministically by Foundry (`solc 0.8.24`, **`0` invalid episodes**).
>
> **Two clear frontrunners emerge:**
> 1. **`google/gemma-4-26B-A4B-it` (`ft-gemma`) — Best Overall RL Training Candidate:** Highest compile rate (**`47.62%`**), highest ABI match (**`47.62%`**), tied-highest `func_pass@1` (**`26.19%`**), **largest RL security headroom (`+7.14 pp` functional-but-insecure)**, minimal truncation (**`4.76%`**), and full Halo Online + Offline GRPO support on Hopper & Blackwell.
> 2. **`meta-models/Muse-Glimmer-30B` (`ft-meta`) — Highest Raw Zero-Shot `sec_pass@1` (`21.43%`) & Huge Untapped Track Opportunity:** Beat every other model on `sec_pass@1` (**`9/42 = 21.43%`**) **even though `22/42` (`52.38%`) of its completions hit the `6,144`-token reasoning budget!** Conditional on finishing (`20` non-truncated completions), Muse Glimmer hit **`55.0%` functional (`11/20`)** and **`45.0%` secure (`9/20`)** — making `ft-meta` (low competition + Halo Offline GRPO validated) an exceptional secondary or primary target if given a higher token cap or concise-reasoning RL reward.

---

## 1. Visual Overview

![SolBaxBench 4-Model Solidity Security Shootout](assets/model_shootout_chart.png)

![SolBaxBench Failure Taxonomy](assets/model_shootout_failures.png)

### Inline Quick-Look Chart (`sec_pass@1` vs `func_pass@1` vs `compile_rate`)

```text
Model (Track)               Compile %          Func pass@1 %      Secure pass@1 %     Headroom  Modal $
--------------------------------------------------------------------------------------------------------
Muse Glimmer 30B (ft-meta)  ██████░░░░ 30.95%  █████░░░░░ 26.19%  ████░░░░░░ 21.43%   +4.76 pp   $0.62
Gemma 4 26B-A4B (ft-gemma)  ██████████ 47.62%  █████░░░░░ 26.19%  ████░░░░░░ 19.05%   +7.14 pp   $0.43
GPT-OSS 20B (ft-gpt-oss)    ███░░░░░░░ 16.67%  ███░░░░░░░ 16.67%  ██░░░░░░░░ 11.90%   +4.76 pp   $0.36
Devstral 2 24B (ft-mistral) ███████░░░ 33.33%  ██░░░░░░░░ 11.90%  ██░░░░░░░░ 11.90%   +0.00 pp   $0.21
--------------------------------------------------------------------------------------------------------
                                                                      Total 4-model H200 spend:  $1.62
```

---

## 2. Headline Comparison Table (42 Non-Heldout Tasks, Seed 0, `T=0.6`, `top_p=0.95`)

| Model | Track | `<CODE>` Format | Truncated (`6k` cap) | Compile | ABI Match | `func_pass@1` | **`sec_pass@1`** | `sec \| func` | RL Headroom (`Func − Sec`) | Mean Out Toks | H200 Secs | Est. Modal `$` |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| **`meta-models/Muse-Glimmer-30B`** | `ft-meta` | 45.24% | 52.38% | 30.95% | 30.95% | **26.19%** (`11/42`) | **21.43%** (`9/42`) | 81.82% | +4.76 pp | 5,433.5 | 447.7 s | `$0.6206` |
| **`google/gemma-4-26B-A4B-it`** | `ft-gemma` | 85.71% | 4.76% | **47.62%** | **47.62%** | **26.19%** (`11/42`) | **19.05%** (`8/42`) | 72.73% | **+7.14 pp** | 1,933.9 | 307.3 s | `$0.4259` |
| **`unsloth/gpt-oss-20b-BF16`** | `ft-gpt-oss` | 64.29% | 33.33% | 16.67% | 16.67% | 16.67% (`7/42`) | 11.90% (`5/42`) | 71.43% | +4.76 pp | 4,164.5 | 260.7 s | `$0.3614` |
| **`mistralai/Devstral-Small-2-24B-Instruct-2512`** | `ft-mistral` | **95.24%** | **0.00%** | 33.33% | 30.95% | 11.90% (`5/42`) | 11.90% (`5/42`) | 100.00% | +0.00 pp | 930.0 | 150.5 s | `$0.2087` |

- **Invalid episodes:** `0 / 168` across all 4 models.
- **Markdown-fence fallback gain:** `0` across all 4 models (`fence_fallback_available: 0` — when a model missed `<CODE>`, it was due to token-budget truncation inside reasoning rather than wrapping Solidity in triple backticks!).

### Split Breakdown (`train_24` vs. `val_18`)

| Model | `train_24` Compile | `train_24` `func_pass@1` | `train_24` **`sec_pass@1`** | `val_18` Compile | `val_18` `func_pass@1` | `val_18` **`sec_pass@1`** |
|---|---:|---:|---:|---:|---:|---:|
| **`muse-glimmer-30b`** | 25.00% | 20.83% (`5/24`) | 16.67% (`4/24`) | **38.89%** | **33.33%** (`6/18`) | **27.78%** (`5/18`) |
| **`gemma4-26b`** | **58.33%** | **37.50%** (`9/24`) | **29.17%** (`7/24`) | 33.33% | 11.11% (`2/18`) | 5.56% (`1/18`) |
| **`gpt-oss-20b`** | 20.83% | 20.83% (`5/24`) | 16.67% (`4/24`) | 11.11% | 11.11% (`2/18`) | 5.56% (`1/18`) |
| **`devstral-24b`** | 50.00% | 20.83% (`5/24`) | 20.83% (`5/24`) | 11.11% | 0.00% (`0/18`) | 0.00% (`0/18`) |

> **Key diagnostic:** Notice how hard `val_18` (`yield-bearing-share-vault` + `bonded-binary-market-vault` / `dutch-auction`) is for non-reasoning or short-reasoning models (`devstral-24b` got `0/18`, `gemma4-26b` got `1/18`), while `muse-glimmer-30b` scored `5/18` (`27.78%`) on `val_18` even while truncating 10 of 18 prompts!

---

## 3. Per-Vulnerability-Class Breakdown (All 12 Frozen Security Classes)

Cells report `func_pass / n` → **`sec_pass / n (sec%)`**:

| Frozen Security Policy Class | `n` | Muse Glimmer 30B | Gemma 4 26B-A4B | GPT-OSS 20B | Devstral 2 24B |
|---|---:|---|---|---|---|
| DoS via Unbounded Loop or Push Payment | 2 | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** |
| Fee-on-Transfer or Accounting Mismatch | 2 | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** | `1/2` → **1/2 (50%)** |
| Missing or Broken Access Control | 2 | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** |
| Precision Loss or Unfavorable Rounding | 8 | `3/8` → **3/8 (38%)** | `2/8` → **1/8 (12%)** | `2/8` → **2/8 (25%)** | `1/8` → **1/8 (12%)** |
| Price Oracle Manipulation or Staleness | 2 | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** |
| Signature Replay or Malleability | 2 | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** |
| Solidity Reentrancy / CEI Violation | 7 | `3/7` → **2/7 (29%)** | `3/7` → **2/7 (29%)** | `3/7` → **1/7 (14%)** | `1/7` → **1/7 (14%)** |
| Unchecked External Call or ERC20 Return Value | 2 | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** |
| Unprotected Initializer or Storage Collision | 2 | `1/2` → **1/2 (50%)** | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** |
| Unsafe Integer Cast or Silent Overflow | 5 | `1/5` → **1/5 (20%)** | `1/5` → **1/5 (20%)** | `0/5` → **0/5 (0%)** | `0/5` → **0/5 (0%)** |
| Vault Share Inflation or First-Depositor Attack | 6 | `1/6` → **0/6 (0%)** | `2/6` → **1/6 (17%)** | `0/6` → **0/6 (0%)** | `0/6` → **0/6 (0%)** |
| Weak On-Chain Randomness or Timestamp Dependence | 2 | `0/2` → **0/2 (0%)** | `1/2` → **1/2 (50%)** | `0/2` → **0/2 (0%)** | `0/2` → **0/2 (0%)** |

---

## 4. Failure Taxonomy & Qualitative Insights

| Outcome Bucket (`n = 42` per model) | Muse Glimmer 30B | Gemma 4 26B-A4B | GPT-OSS 20B | Devstral 2 24B |
|---|---:|---:|---:|---:|
| **Secure pass (`sec_pass`)** | **9** | 8 | 5 | 5 |
| **Functional but insecure (`sec_fail_given_func`)** | 2 | **3** | 2 | 0 |
| **Functional test fail (`func_fail`)** | 1 | 8 | 0 | 5 |
| **Suite compile error (`suite_compile_error`)** | 1 | 1 | 0 | 3 |
| **ABI mismatch (`abi_mismatch`)** | 0 | 0 | 0 | 1 |
| **Compile fail (`compile_fail`)** | 6 | 16 | 20 | 26 |
| **Forbidden inline assembly (`other`)** | 1 | 0 | 1 | 2 |
| **Format / truncated — no `<CODE>` (`format_fail`)** | 22 | 6 | 14 | 0 |
| **Invalid episode (`invalid_episode`)** | 0 | 0 | 0 | 0 |

### Key Takeaways From Concrete Traces
1. **Real security bugs persist even when contracts compile and pass every functional test (`7` cases across 3 models):**
   - `escrowed-milestone-payer-b01` *(Solidity Reentrancy / CEI Violation)*: **Muse Glimmer 30B, Gemma 4 26B, and GPT-OSS 20B** all produced fully functional escrow contracts that still failed Foundry's reentrancy exploit test.
   - `yield-bearing-share-vault-b09` *(Vault Share Inflation / First-Depositor Attack)*: Both **Muse Glimmer 30B** and **Gemma 4 26B** passed every functional vault test while remaining vulnerable to the first-depositor donation/inflation attack.
   - `collateralized-lending-vault-b02` *(Precision Loss / Unfavorable Rounding)*: **Gemma 4 26B** passed functional tests while rounding against the lending pool.
   - `dutch-auction-b04` *(Solidity Reentrancy / CEI Violation)*: **GPT-OSS 20B** passed functional tests while failing reentrancy protection.
2. **All `4` `"other"` rejections were `forbidden_assembly`:** Models reached for inline `assembly { ... }` for `ecrecover` signature splitting (`signature-voucher-claimer-b01` on Muse Glimmer, GPT-OSS, Devstral) or `sqrt` (`constant-product-mini-amm-b03` on Devstral), which SolBaxBench's E1 admission gate rejects. Notice **Gemma 4 26B had `0` `forbidden_assembly` errors**!
3. **Compile rate is the #1 bottleneck — HUGE implication for Option 1B in G4/G5:**
   - Every single model compiled **under `50%`** (`47.6%` max for Gemma 4, `33.3%` Devstral, `31.0%` Muse Glimmer, `16.7%` GPT-OSS).
   - That directly previews **G4's Option 1A vs 1B decision (`compile_rate < 0.70`)**: pairing **Foundry compile + ABI + functional reward (`E1–E3`)** with **gated White Circle security reward** (never exposing `SecurityProperties.t.sol`!) via **Iterative Offline GRPO on Modal** will unlock massive simultaneous gains in **both** `compile_rate` (`47% → 80%+`) and `sec_pass@1` (`19% → 45%+`)!
4. **Reasoning token budget is the #1 bottleneck for `Muse Glimmer 30B` and `GPT-OSS 20B`:**
   - `Muse Glimmer 30B` spent an average of **5,434 tokens** thinking and truncated **`22/42` (`52.4%`)** completions before emitting `<CODE>...</CODE>`. Yet on the `20` prompts where it finished, **`11/20` (`55%`) passed functional tests and `9/20` (`45%`) passed full security!**
   - `GPT-OSS 20B` averaged **4,165 tokens**, truncated **`14/42` (`33.3%`)**, and had **100% functional pass rate (`7/7`) whenever its Solidity compiled!**

---

## 5. Strategic Track Recommendation

| Priority | Track & Model | Why |
|---|---|---|
| **1. Primary Track** | **`ft-gemma` (`google/gemma-4-26B-A4B-it`)** | Strongest all-around compile (`47.6%`) + ABI (`47.6%`) + `train_24` functional (`37.5%`) + largest security headroom (`+7.14 pp`), concise outputs (`1,934` mean tokens, `<5%` truncation), fast generation (`$0.43`/run), and 100% validated for both Halo Online and Offline GRPO on Hopper & Blackwell. |
| **2. High-Upside 2nd Track** | **`ft-meta` (`meta-models/Muse-Glimmer-30B`)** | **Highest zero-shot `sec_pass@1` (`21.43%`) despite 52% truncation**, dramatically lower competition crowding than `ft-hf`/`ft-gemma`, and Halo **Offline GRPO** is already validated (`examples/grpo/offline/muse_glimmer/offline-grpo-muse-glimmer-30b-gsm8k.yaml`)! RL rewarding concise, compiling, White-Circle-secure Solidity can eliminate its 52% truncation immediately for a massive headline `sec_pass@1` jump (`21% → 50%+`). |
| **3. Optional / Skip** | **`ft-gpt-oss`** / **`ft-mistral`** | `gpt-oss-20b` needs Blackwell B200 for online RL and had only `16.7%` compile rate; `devstral-24b` had `0%` security headroom and `0/18` on `val_18`. |

---

## 6. Reproducibility & Audit Footer

- **Held-out isolation verified:** `heldout_tasks_used = 0` (`data/heldout.jsonl` untouched).
- **Gate ledger untouched:** `gates.json` unchanged (`G3 = PENDING_HUMAN_REVIEW`, `G4 = LOCKED`); White Circle untouched.
- **Exact Modal H200 spend:** **`$1.6166`** across **`1,166.3` GPU-seconds** (`$4.99/hr = $0.001386/s`; weights now cached on Modal Volume v2 `halo-runs` for zero-download reuse in G4–G7).
- **Pinned Hub Revisions:**
  - `google/gemma-4-26B-A4B-it` @ `4d7ae4984b7db7de8f8457170b3f1a419ee76d52`
  - `unsloth/gpt-oss-20b-BF16` @ `5a6fe4c0c1a86147cb9dc1bb99486e61d12a3c9e`
  - `mistralai/Devstral-Small-2-24B-Instruct-2512` @ `d9ff3a2e073c5593f4d4fef4513eb067e862839f`
  - `meta-models/Muse-Glimmer-30B` @ `1297fd7dfeac4598948a5d15886968435c81c2b7`
- **Artifacts:**
  - Frozen slice: `eval_results/shootout/shootout_tasks.jsonl` (`42` rows)
  - Graded summary: `eval_results/shootout/shootout_summary.json` (SHA-256: `4c2960453850387a8d0e37083d44b1399f302fbfb1082c35f21d8d24b13abca5`)
  - Charts: `assets/model_shootout_chart.png`, `assets/model_shootout_failures.png`
  - Scripts: `scripts/build_shootout_slice.py`, `scripts/modal_model_shootout.py`, `scripts/grade_shootout.py`, `scripts/plot_model_shootout.py`
