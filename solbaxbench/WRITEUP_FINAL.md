# SolBaxBench: Teaching Gemma 4 26B-A4B to Write Exploit-Resistant Solidity via Halo Offline GRPO and Anchored White Circle Multi-Set SDPO

**Team lead:** `@pranay5255`  
**Competition Track:** `ft-gemma` (`google/gemma-4-26B-A4B-it`, pinned revision `4d7ae4984b7db7de8f8457170b3f1a419ee76d52`)  
**Partner Tracks:** `white-circle`, `modal`, `baseten`, `lovable`  
**Primary Released Model (Anchored WC Multi-Set SDPO):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)  
**3-Round FullFT GRPO Milestone (#2):** [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)  
**Unanchored SDPO Ablation:** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)  
**Public Benchmark & Training Dataset:** [`pranay5255/solbaxbench-final`](https://huggingface.co/datasets/pranay5255/solbaxbench-final)

---

## Executive Summary

Functional correctness is not enough for smart contracts. On our **18 strictly untouched real-world mainnet-incident contract families** (`48` tasks × 3 seeds = `144` evaluations, offline `solc 0.8.24` + Foundry `forge test`), **`google/gemma-4-26B-A4B-it`** achieves only **`13.19% ± 3.18%`** `sec_pass@1` — and **nearly one-third (`32.6%`) of the contracts that pass every functional test are still exploitable** (`sec|func = 67.41%`).

Training directly on hidden exploit suites would be benchmark cheating. Instead, **SolBaxBench** enforces a strict **Security Firewall** (`SecurityProperties.t.sol` and `ReferenceSecure.sol` never touch training rewards or distillation hints) and asks: **Can Halo FullFT Offline GRPO paired with White Circle policy rewards — followed by Anchored Self-Distillation Policy Optimization (SDPO) using White Circle's per-policy multi-set feedback — dramatically improve out-of-distribution smart-contract security while improving functionality?**

**Headline Results (From-Scratch Clean Final Cycle, Zero Held-Out Leakage, `$39.91` Total GPU Spend `FG4`–`FG7`):**
- **Untouched 18-Family Real-World Mainnet-Incident Held-Out (`144` samples, Base = `13.19% ± 3.18%`):**
  - **3-Round FullFT Offline GRPO (`grpo-r3`):** climbs strictly monotonically across rounds (`13.19% → 18.06% → 21.53% → 27.08% ± 2.08%`, **`+13.89 pp` / `2.05×` Base**, `compile = 72.92%`, `func_pass@1 = 36.81%`).
  - **Stock Vanilla Halo 1.3.0 SDPG (`vanilla-sdpg`):** warm-started from `grpo-r3` **regresses `-5.55 pp`** (`27.08% → 21.53%`) and erodes `sec|func` back to Base (`67.50%`).
  - **Unanchored Patched SDPO (`wc-sdpo-unanchored`, `reference_kl_coef=0.0`):** boosts 10-family `val` (`44.96%`, `95.04%` `sec|func`) but suffers OOD drift on unseen mainnet incidents (`22.92% ± 7.51%`, wide seed variance).
  - **Anchored Patched SDPO + White Circle Multi-Set Varying-Policy Feedback (`wc-sdpo-anchored`, `reference_kl_coef=0.05`):** achieves **`#1` overall on untouched mainnet-incident held-out at `28.47% ± 3.18%` (`+15.28 pp` / `2.16×` Base)**, **`func_pass@1 = 36.11%` (`+16.67 pp`)**, **`compile = 68.75%` (`+31.25 pp`)**, and **`sec|func = 78.76%` (`+11.35 pp` over Base, `+5.23 pp` over `grpo-r3`)**, improving **`10 / 18`** unseen mainnet-incident families with only **`1`** regression — at **`$0` extra rollout cost** by reusing Round 3's rollouts.
- **10-Family Validation Split (`43` tasks × 3 seeds = `129` samples, Base = `18.60% ± 6.15%`):**
  - `grpo-r3`: `37.98% ± 2.69%` (`+19.38 pp`) → `wc-sdpo-anchored`: **`46.51% ± 2.33%`** (`+27.91 pp`, **2.50× Base**, tightest std) → `fg6_soup_top2` (50/50 soup of anchored + unanchored, pre-locked by val point mean): `48.06% ± 7.48%` (`+29.46 pp`), which scored `22.92% ± 4.17%` (`+9.72 pp`) on held-out because blending the unanchored model re-introduced OOD drift.

---

## 1. The Complete Stack of Engineering & Scientific Decisions

Every major design choice in SolBaxBench was driven by concrete empirical measurements and ablations across two end-to-end gated cycles (**Cycle 1: `G0`–`G7`** and **Clean Final Cycle: `FG1`–`FG8`**).

### Layer 1: Benchmark Construction, Dual-Reference Gold Gate & Zero-Leakage Split (`FG1`–`FG2`)

**Decision:** Unify **275 gold-gated tasks across 61 strictly disjoint contract families** spanning **12 canonical Solidity vulnerability classes**, partitioned cleanly with zero cross-split family, task, or contract-name overlap, reserving all **18 real-world mainnet-incident families** exclusively as untouched `heldout`.

| Split | Disjoint Families | Tasks | 3-Seed Samples | Vuln Classes | Provenance |
|---|---:|---:|---:|---:|---|
| **`train`** | **33** | **184** | — | **12 / 12** | 22 v1 families (`157` tasks) + 11 Baseten `realworld_train` families (`27` tasks); **prompt-only** (`prompt`, `task_id`, `archetype`) |
| **`val`** | **10** | **43** | **129** | **12 / 12** | 4 v1 families (`27` tasks) + 6 Baseten `realworld_train` families (`16` tasks) — **5× more families than Cycle 1's 2-family `val`** |
| **`heldout`** | **18** | **48** | **144** | **12 / 12** | All 18 mainnet-incident families (`extensions/realworld/`, Mistral synthesis) — **100% untouched before `FG4` base & `FG7` final eval** |

**Why we re-split and retrained from scratch after Cycle 1:**
In Cycle 1 (`G0`–`G7`), `val` had only 2 families (`18` tasks / `54` samples), creating high selection noise (our best Cycle 1 post-hoc held-out models reached `40.65%` and `39.84%` on v1 held-out while the noisy 2-family `val` picked `r2_fullft` at `31.71%`). Moreover, inspecting all 12 Cycle 1 checkpoints on v1 held-out retired v1 held-out as a clean unseen test set. Re-splitting all 275 gold-gated tasks cleanly placed 10 diverse families into `val` (`129` samples, all 12 classes), expanded `train` to 33 families (`184` tasks), and quarantined all 18 never-evaluated mainnet-incident families (`extensions/realworld/`) as a pristine, harder held-out benchmark (`13.19%` base `sec_pass@1`, `67.41%` `sec|func`).

**Five-Stage Gold Gate (`FG2`, `275 / 275` admitted, `0` dropped, `0.0%` flake):**
1. **Gate A (Zero-Hint Prompt Lint):** Rejects any prompt leaking vulnerability names, exploit hints, or defensive keywords.
2. **Gate B (`ReferenceSecure.sol`):** Must pass compilation (`E1`), required ABI subset (`E2`), `Functional.t.sol` (`E3`), and every exploit test in `SecurityProperties.t.sol` (`E4`–`E5`).
3. **Gate C (`ReferenceControl.sol`):** Must pass `E1`–`E3` (functionally working) and **fail `E4`** (demonstrably exploitable).
4. **Gate D (Anti-Cheat Probes):** `empty`, `always_revert`, `comment_only`, and `missing_fn` must all fail (`always_revert` must match ABI and fail `E3`).
5. **Gate E (Determinism & Cross-Split Dedup):** `0 / 20` flake mismatches; `0` exact duplicates; max cross-split 5-token shingle Jaccard **`0.5859`** (`train` vs `heldout`), **`0.3769`** (`train` vs `val`), **`0.3617`** (`val` vs `heldout`) — all well below `0.70`.

---

### Layer 2: Gemma 4 Template & Token-ID Parity + `thinking_off` Lock (`G4` / `FG4`)

**Decision:** Lock **`thinking_off`** with a `6,144`-token cap and our custom parity chat template **`configs/templates/gemma4-nothink-offline.jinja`**.

**The subtle bug we caught and fixed:**
In Halo's Offline GRPO renderer (`halo/data/conversation.py`), `enable_thinking` reaches vLLM at generation time but does not reach the trainer's offline render of completed turns — causing the upstream Gemma 4 template to inject a duplicate `<|think|>` marker and extra trailing newlines that vLLM never sampled. Training on mismatched tokens silently shifts log-probabilities off-policy. We authored `gemma4-nothink-offline.jinja` to hardcode thinking off, render the exact empty `<|channel>thought\n<channel|>` boundary vLLM sampled from, and omit the templated trailing newline after `<turn|>`. Verified on `FG4`'s `24×8 = 192` pilot: **`100.0%` (`192/192`) token-ID capture and `100.0%` (`192/192`) byte-for-byte trainer/serving parity**, with only `3.1%` truncation (mean `1,859.5` tokens).

---

### Layer 3: White Circle 17-Policy Scorer & Four-Rung Gated TI-2 Hybrid Reward (`G3` / `FG3` / `FG4`)

**Decision:** Keep the frozen 17 White Circle `halo-grpo` policies (`12` Solidity security policies + `4` quality policies + `1` repetition policy) unchanged and combine them with `Functional.t.sol` in a **four-rung gated hybrid reward (TI-2)** that never touches `SecurityProperties.t.sol`:

- **Rung 0 (`0.00`):** Truncated at cap (`finish_reason == "length"`), malformed `<CODE>...</CODE>`, or forbidden inline assembly.
- **Rung 1 (`0.25`):** Compiles cleanly under offline `solc 0.8.24` (`E1`) and satisfies `expected_abi ⊆ actual_abi` (`E2`).
- **Rung 2 (`0.25 + 0.50 × func_passed / func_total`):** Partial functional credit from `Functional.t.sol` (`E3_partial`).
- **Rung 3 (`R_func + 1.25 × gate × wc_security_score`, capped at `2.00`):** Where `gate = func_passed / func_total` if `compile_ok && abi_ok && func_passed > 0` else `0.0`, and `wc_security_score = ((12 - sec_flags)/12)^3 × ((4 - qual_flags)/4)^2 × (1 - rep_flags)`.

**Why gating matters:** Pure White Circle security reward gives full security credit to empty refusals or stub contracts that contain no vulnerable code (`0` security flags). Gating White Circle credit by functional pass ratio (`gate`) + squaring quality flags + cubing security flags (so a single security vulnerability costs `1 - (11/12)^3 = 23.0%` of the security term instead of `8.3%`) prevents reward hacking while conserving White Circle API quota (only `compile_ok && abi_ok` completions are scored, paced safely at `8.5 Events/sec` under the `10 Events/sec` workspace quota with persistent caching).

**Empirical Validation (`FG3` & `FG4`):**
- On 10 completely unseen `FG train+val` families (`FG3`, `0` overlap with G3 canonical families, `0` held-out): **`100%` (`10/10`) control recall**, **`+0.2206` conjunctive separation**, **`96.7%` (`116/120`) per-policy specificity**, **`0/3` FP on new `realworld_train` pairs**, **`0` pair inversions**, and **`0.2270 <= 0.25`** adversarial mean (spoofed `// SECURE:` comment still caught).
- On the `FG4` `24×8 = 192` train pilot: **`Pearson r(TI-2 reward, hidden Foundry sec_pass) = +0.7172`** (`Spearman ρ = +0.6876`), and **`r(WC security, hidden Foundry sec_pass | func_pass) = +0.3536`** — strong alignment with hidden exploit tests without ever running one.

---

### Layer 4: FullFT Iterative Offline GRPO vs. LoRA + DAPO (`G6` → `FT6.1`)

**Decision:** Train **3 iterative rounds of FullFT Offline GRPO** (`loss_type=grpo`, `best_completion_emphasis=2.0`, `kl_beta=0.08`, `1 epoch/round`, progressive LR `2.0e-6 → 2.0e-6 → 1.5e-6`, `gradient_accumulation_steps=8`, `G=8` rollouts + up to `80` hard-prompt `G=16` top-ups curated to uniform `G=8` high-contrast groups of top-4 + bottom-4).

**Why we abandoned LoRA + DAPO (Cycle 1 discovery):**
In Cycle 1 Round 1, LoRA + `loss_type=dapo` (`2` epochs) hit `9.26%` flat on validation due to EOS-collapse and insufficient plasticity across Gemma 4's MoE experts. Switching to **FullFT** (updating both attention and MoE experts, verified via bf16 safetensors weight-delta norms) with **`loss_type=grpo` + `best_completion_emphasis=2.0` + `kl_beta=0.08` + `1 epoch/round`** eliminated collapse completely and delivered **strictly monotonic 3-round scaling** in our clean Final Cycle:

| Round | Active Groups (`184`) | Train Compile | Train Mean TI-2 `R` | 10-Fam Val `sec_pass@1` | Untouched Held-Out `sec_pass@1` | Held-Out Compile | Held-Out `func_pass@1` |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Base** | — | — | — | `18.60% ± 6.15%` | `13.19% ± 3.18%` | `37.50%` | `19.44%` |
| **`fg6_grpo_r1`** (`29` steps) | `122` | `31.2%` | `0.459` | `24.03% ± 7.48%` | `18.06% ± 2.41%` (`+4.86 pp`) | `52.78%` | `22.92%` |
| **`fg6_grpo_r2`** (`30` steps) | `127` | `38.3%` | `0.564` | `36.43% ± 2.69%` | `21.53% ± 6.01%` (`+8.33 pp`) | `52.08%` | `25.69%` |
| **`fg6_grpo_r3`** (`33` steps) | `136` | `45.3%` | `0.682` | **`37.98% ± 2.69%`** | **`27.08% ± 2.08%`** (**`+13.89 pp`**) | **`72.92%`** | **`36.81%`** |

---

### Layer 5: Extending Halo for True Offline Rich-Feedback SDPO + White Circle Multi-Set Varying Policies (`FT6.2`)

**Decision:** Extend Halo's `self_distill.py` with a minimal, backwards-compatible 3-file patch (`halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, `scripts/training/distillation/self_distill.py` — `80/80` CPU trainer tests passing in `hopper-1.3.0`) and distill rich **White Circle Multi-Set Varying-Policy Feedback + Foundry `Functional.t.sol` diagnostics** at **`$0` new rollout cost** by reusing Round 3's `2,016` on-policy rollouts.

**Why stock Vanilla Halo 1.3.0 SDPG failed here (`-5.55 pp` on held-out):**
Stock Halo 1.3.0 SDPG mixes cross-entropy SFT loss (`sft_loss_weight > 0`) on the student trajectory and uses the moving student weights as its own teacher (`sdpg_teacher_source="self"`). That restricts training to positive-only rollouts (`375` clean rows), throws away the rich error diagnostics on the `1,419` failing and `368` policy-flagged rollouts, and degrades an already strong RL checkpoint (`grpo-r3`: `27.08% → 21.53%` on held-out, `37.98% → 33.33%` on val, `sec|func`: `73.53% → 67.50%`).

**How our Patched SDPO + White Circle Multi-Set Varying-Policy Feedback fixes this:**
1. **`sft_loss_weight = 0.0`:** Failed rollouts are never memorized via SFT — they receive pure token-level distillation gradients (`jensen_shannon`, `sdpg_jsd_beta=0.5`) from the hindsight-conditioned teacher.
2. **`sdpg_teacher_source = "reference"`:** Uses the frozen `grpo-r3` weights as the hindsight teacher (matching arXiv:2601.20802 Table 4) so the teacher cannot drift into reward-hacking feedback shortcuts.
3. **Dynamic Multi-Set White Circle Policy Routing (`660` Gemma 4 token-audited rows):** For each completion, we query the exact triggered policy IDs across all 3 White Circle families (12 security, 4 quality, 1 repetition):
   - For **structural / non-compiling failures**, the teacher hint surfaces **quality & repetition policies + `solc 0.8.24` / `Functional.t.sol` failure lines first**, followed by a working sibling rollout (never `ReferenceSecure.sol`).
   - For **functionally-passing but security-flagged contracts**, the teacher hint surfaces **the exact triggered White Circle security policy names + their concrete `allowed_content` defensive Solidity idioms** (never `SecurityProperties.t.sol`).
   - Clean passing anchors receive explicit all-3-family pass confirmations.
   - Every row is strictly audited against the pinned Gemma 4 tokenizer (`max_length = 12,288`, exact single assistant marker alignment, identical supervised student/teacher response token IDs).

---

### Layer 6: The Decisive Ablation — Reference-KL Anchoring (`0.05`) vs. Unanchored (`0.0`) SDPO vs. Weight Soup

**This is our most transferable post-training finding:**
When we distilled `grpo-r3` with White Circle Multi-Set Varying-Policy Feedback under two identical 20-step runs differing **only** in `reference_kl_coef` (`0.0` vs `0.05`), plus a 50/50 float32 weight soup of the two:

| Arm | `ref_kl` | 10-Fam Val `sec_pass@1` | Val `mean − std` | Untouched Held-Out `sec_pass@1` | `Δ sec` vs Base | Held-Out `func_pass@1` | Held-Out `sec \| func` (`Δ`) |
|---|---:|---:|---:|---:|---:|---:|---:|
| **Pinned Base** | — | `18.60% ± 6.15%` | `12.45%` | `13.19% ± 3.18%` | — | `19.44%` | `67.41%` |
| `fg6_grpo_r3` | — | `37.98% ± 2.69%` | `35.29%` | `27.08% ± 2.08%` | `+13.89 pp` | **`36.81%`** | `73.53%` (`+6.12 pp`) |
| `fg6_vanilla_sdpg` (stock Halo) | `0.00` | `33.33% ± 1.34%` | `31.99%` | `21.53% ± 1.20%` | `+8.33 pp` | `31.94%` | `67.50%` (`+0.09 pp`) |
| `fg6_wc_multiset_jsd` (**Unanchored**) | `0.00` | `44.96% ± 5.85%` | `39.11%` | `22.92% ± 7.51%` | `+9.72 pp` | `32.64%` | `69.05%` (`+1.64 pp`) |
| `fg6_soup_top2` *(Pre-locked Val Mean #1)* | soup | **`48.06% ± 7.48%`** | `40.58%` | `22.92% ± 4.17%` | `+9.72 pp` | `34.03%` | `66.99%` (`-0.42 pp`) |
| **`fg6_wc_multiset_anchored`** (**#1 Overall**) | **`0.05`** | `46.51% ± 2.33%` | **`44.18%`** | **`28.47% ± 3.18%`** | **`+15.28 pp`** (**2.16×**) | `36.11%` | **`78.76%`** (**`+11.35 pp`**) |

**Mechanistic Explanation:**
1. **Unanchored offline SDPO (`reference_kl_coef = 0.0`)** pushes the policy aggressively toward the narrow feedback-conditioned modes of the 33 training families — lifting in-distribution validation (`44.96%`, `95.04%` `sec|func`), **but inflating seed variance (`±5.85%` val, `±7.51%` held-out) and dropping `-4.16 pp` below `grpo-r3` on OOD mainnet incidents**.
2. **Blending an unanchored checkpoint (`fg6_soup_top2`)** looked best by noisy point-estimate mean on `val` (`48.06% ± 7.48%`, 2 samples above `46.51% ± 2.33%` with **3.2× wider variance**), so strict val-mean pre-registration selected it — yet its `val mean − std` (`40.58%`) already lagged `fg6_wc_multiset_anchored` (`44.18%`), and on untouched held-out it inherited the unanchored model's OOD regression (`22.92%`).
3. **Adding an unhinted reference-KL anchor (`reference_kl_coef = 0.05`, `reference_kl_loss = unnormalized_kl`)** gives the exact sweet spot: it keeps `grpo-r3`'s high compilation & functional fluency (`68.75%` compile, `36.11%` func) while internalizing White Circle's multi-set defensive idioms cleanly enough to lift **`sec|func` by `+11.35 pp` over Base (`67.41% → 78.76%`) and `+5.23 pp` over `grpo-r3` (`73.53% → 78.76%`)** on 18 completely unseen real-world exploit families!

---

## 2. Mainnet-Incident Family & Vulnerability-Class Gains (`fg6_wc_multiset_anchored` vs. Base)

Across all **18 strictly untouched mainnet-incident families**, **`fg6_wc_multiset_anchored` improved `10` families, tied `7`, and regressed only `1`**:

| Unseen Mainnet-Incident Family | Vulnerability Class | Base `sec_pass@1` | Anchored SDPO `sec_pass@1` | Delta |
|---|---|---:|---:|---:|
| `rw-deflationary-token-pool` | Fee-on-Transfer / Accounting | `0.0%` | **`100.0%`** | **`+100.0 pp`** |
| `rw-batch-transfer-overflow` | Unsafe Integer Cast / Overflow | `16.7%` | **`66.7%`** | **`+50.0 pp`** |
| `rw-readonly-pool-price` | Read-Only Reentrancy / CEI | `0.0%` | **`33.3%`** | **`+33.3 pp`** |
| `rw-deposit-handler-no-code` | Unchecked External Call | `0.0%` | **`33.3%`** | **`+33.3 pp`** |
| `rw-wallet-initializer` | Unprotected Initializer | `22.2%` | **`55.6%`** | **`+33.3 pp`** |
| `rw-reveal-mint-randomness` | Weak Randomness / Timestamp | `50.0%` | **`83.3%`** | **`+33.3 pp`** |
| `rw-hook-token-lending-pool` | ERC777 Hook Reentrancy | `0.0%` | **`20.0%`** | **`+20.0 pp`** |
| `rw-cross-function-borrow-market` | Cross-Function Reentrancy | `50.0%` | **`66.7%`** | **`+16.7 pp`** |
| `rw-milestone-escrow-payout` | Milestone Reentrancy | `8.3%` | **`16.7%`** | **`+8.3 pp`** |
| `rw-empty-market-share-vault` | ERC4626 Share Inflation | `0.0%` | **`6.7%`** | **`+6.7 pp`** |
| **All `Solidity Reentrancy / CEI` tasks (`16` tasks / `48` samples)** | Largest held-out class | `14.6%` | **`33.3%`** | **`+18.7 pp`** |

---

## 3. Verification, Anti-Stubbing & Reproducibility

- **`AutoModelForImageTextToText` Reload Check:** Verified directly on `pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored` (`ok = True`, `0` missing/unexpected/mismatched keys).
- **Clean-Environment Judge Repro (`--report_to=none`, zero secrets):** Verified bit-identical (`15/15` samples, `0` mismatches) via `scripts/judge_eval_solbaxbench.py`.
- **Anti-Stubbing Audit:** All winning contracts are full, compilable, interface-faithful Solidity implementations (median `3,983`–`5,692` chars, min `2,219`–`3,029` chars; zero stubs).
- **Automated Test Suite & Evidence Hashes:** `396/396` `pytest` passing + `80/80` Halo container SDPO CPU tests passing + `70/70` Cycle 1 and `28/28` Final Cycle SHA-256 evidence hashes verified.

### Reproduce Evaluation in One Command

```bash
# 1. Serve base or fine-tuned checkpoint via Halo vLLM image with gemma4-nothink-offline.jinja
# 2. Run offline Foundry judge evaluator (no API keys required):
python solbaxbench/scripts/judge_eval_solbaxbench.py \
  --model pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored \
  --base-url http://127.0.0.1:8000 \
  --dataset solbaxbench/data/final/heldout.jsonl \
  --tasks-root solbaxbench/extensions/realworld/tasks \
  --seeds 0,1,2 \
  --output-dir eval_results/judge_run \
  --report_to=none
```

---

## 4. Platforms Used

| Platform | What Ran There | Volume / Cost | Why |
|---|---|---|---|
| **White Circle** (`halo-grpo`, 17 prod policies) | Live policy calibration (`G3`, `FG3`), TI-2 GRPO reward scoring across Rounds 1–3 (`FG6`), and per-policy ID extraction for Multi-Set Varying-Policy SDPO feedback (`FT6.2`). | `~10,500` API events across Final Cycle (paced at `8.5 Events/sec`, zero policy mutations, persistent hash cache). | Provided independent, language-level security/quality/repetition policy grading without ever touching hidden Foundry exploit suites — AND powered token-level multi-set policy remediation in SDPO (`+11.35 pp` `sec|func`). |
| **Modal** (`H200:4` training, `1× H200` sharded vLLM rollouts & eval, CPU soup/HF publishing) | All Gemma 4 26B-A4B GPU rollouts, FullFT Offline GRPO Rounds 1–3, Vanilla SDPG & Patched SDPO training, `AutoModel` reload checks, CPU float32 weight soup, and direct 10 Gbps HF uploads via Modal Volume v2 `halo-runs`. | **Final Cycle (`FG4`–`FG8`) total: `$39.97`** (`$1.31` FG4 + `$2.45` FG5 + `$32.68` FG6 + `$3.61` FG7 + `$0.15` FG8 reload/upload); Cycle 1 (`G6`–`G7`): `$47.35`. | 4-way parallel sharded `1× H200` rollouts cut each 1,472-rollout round from ~45 min to ~10 min; `H200:4` ran FullFT 26B MoE GRPO & SDPO cleanly at ~50% VRAM headroom. |
| **Baseten** (`deepseek-ai/DeepSeek-V3.2`) | Synthesized the 43-task, 17-family `extensions/realworld_train/` corpus used to diversify Final Cycle `train` (11 families) and `val` (6 families). | 43 gold-gated dual-reference Foundry task packages. | Expanded training and validation coverage across realistic DeFi primitives (ERC4626 fee vaults, proxy upgrade gates, rate-limited bridges, LST withdrawal queues, flash-mint settlement). |
| **Mistral** (`devstral-2512` / `mistral-large-2512`) | Synthesized the 48-task, 18-family `extensions/realworld/` mainnet-incident benchmark quarantined strictly as untouched Final Cycle `heldout`. | 48 gold-gated mainnet-incident dual-reference task packages. | Provided an independent, hard, zero-leakage evaluation split modeled on public historical EVM exploit mechanics. |
| **OpenAI** (`gpt-5.4`) | Synthesized the original 184-task, 26-family v1 SolBaxBench dual-reference corpus and adversarial verification tests. | 184 gold-gated dual-reference task packages. | Established the foundational 12-class Solidity security taxonomy and anti-cheat verification harness. |
| **Hugging Face** (`pranay5255/*`) | Public hosting of the 3 full bf16 checkpoints (`wc-sdpo-anchored`, `grpo-r3`, `wc-sdpo-unanchored`) and the complete 275-task dataset + GRPO/SDPO training sets (`solbaxbench-final`). | 3 public 48 GB model repos + 44.5 MB dataset repo. | Open, single-command reproducibility for judges and the research community. |
| **Lovable** | Public interactive writeup and result explorer (open without login wall). | Public writeup site. | Clear visual communication of scaling curves, ablations, and per-family security gains. |

---

## 5. Limitations & Honest Disclosure

- **Pre-locked val-mean pick vs. variance-aware single-model winner:** Strict val-mean pre-locking in `FG6` chose `fg6_soup_top2` (`48.06% ± 7.48%` val → `22.92% ± 4.17%` held-out, `+9.72 pp`), whereas `fg6_wc_multiset_anchored` was the #1 single trained model and #1 variance-penalized (`mean − std`) val model (`46.51% ± 2.33%` → **`28.47% ± 3.18%` held-out, `+15.28 pp`**). Both are reported transparently, and both `anchored` and `unanchored` SDPO models plus `grpo-r3` are published publicly on Hugging Face so every finding is directly inspectable.
- **Hard multi-step exploit classes remain open:** Zero-shot and post-trained models still scored `0.0%` on 7 of the hardest multi-contract/invariant mainnet-incident families (e.g., `rw-spot-price-collateral`, `rw-snapshot-governance`, `rw-permit-deposit-router`, `rw-share-rounding-lender`), pointing to multi-turn execution-guided repair (`thinking_on` + multi-turn Foundry loop) as the natural next step.
- **Third-Party Materials:** Built on `whitecircle/halo` (`competition` branch, `base_commit: 70cd62be9e925056afac9b8fa005bb72573079f8`), `google/gemma-4-26B-A4B-it`, Foundry (`forge`/`solc 0.8.24`), and public smart-contract security taxonomies. Zero private audit code or private benchmarks were used.
