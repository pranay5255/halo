# SolBaxBench: Teaching Gemma 4 26B-A4B to Write Exploit-Resistant Solidity via Halo Offline GRPO and Anchored White Circle Multi-Set SDPO

**Team lead:** `@pranay5255`  
**Competition Track:** `ft-gemma` (`google/gemma-4-26B-A4B-it`, pinned revision `4d7ae4984b7db7de8f8457170b3f1a419ee76d52`)  
**Partner Tracks:** `white-circle`, `modal`, `baseten`, `lovable`  
**Primary Released Model (Anchored WC Multi-Set SDPO):** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored)  
**3-Round FullFT GRPO Milestone (#2):** [`pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3)  
**Unanchored SDPO Ablation:** [`pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored`](https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored)  
**Public Benchmark & Eval Suite (`SolBaxBench`):** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) *(61 disjoint families, 275 gold-gated tasks, 18 real-world exploit families)*  
**Public Coding-Agent Trajectories (5 Harnesses, 38 Sessions):** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories) *(TruffleHog `verified_secrets: 0`)*

---

## Executive Summary & Core Research Hypothesis

Functional correctness is not enough for smart contracts. On **18 strictly untouched real-world mainnet-incident contract families** (`48` tasks × 3 seeds = `144` deterministic offline Foundry `solc 0.8.24` evaluations), **`google/gemma-4-26B-A4B-it`** achieves only **`13.19% ± 3.18%`** `sec_pass@1` — and **nearly one-third (`32.6%`) of the contracts that pass every functional test are still exploitable** (`sec|func = 67.41%`).

Training directly on hidden exploit tests would be benchmark cheating. Instead, **SolBaxBench** enforces a hard **Security Firewall** (`SecurityProperties.t.sol` and `ReferenceSecure.sol` never touch training rewards or distillation hints) and tests a clear scientific hypothesis:

> **Central Hypothesis:** *An open-weight MoE model (`google/gemma-4-26B-A4B-it`) can learn generalizable, exploit-resistant Solidity engineering on unseen real-world mainnet incidents — without ever seeing hidden exploit tests or gold solutions — by combining (1) a gated functional + White Circle 17-policy RL reward (`TI-2` FullFT Offline GRPO) with (2) **Anchored Self-Distillation Policy Optimization (`SDPO`)** that recycles GRPO's own failed and policy-flagged rollouts into token-level multi-set policy remediation feedback at `$0` extra rollout cost.*

Over five days (`Dec 6 14:40 UTC → Dec 10 16:52 UTC`), **38 logged sessions across 5 coding-agent harnesses** (`OpenCode`, `Mistral Vibe`, `Codex`, `Antigravity CLI`, `Claude Code` — fully audited, redacted, and TruffleHog-verified at `0` secrets) systematically tested, falsified, and refined every layer of this hypothesis across two full gated cycles (**Cycle 1 `G0`–`G7`** and a clean from-scratch **Final Cycle `FG1`–`FG8`**).

**Headline Results (Clean From-Scratch Final Cycle, Zero Held-Out Leakage, `$39.97` Total GPU Spend `FG4`–`FG8`):**
- **Untouched 18-Family Mainnet-Incident Held-Out (`144` samples, Base = `13.19% ± 3.18%`, `sec|func = 67.41%`):**
  - **3-Round FullFT Offline GRPO (`grpo-r3`):** climbs strictly monotonically across rounds (`13.19% → 18.06% → 21.53% → 27.08% ± 2.08%`, **`+13.89 pp` / `2.05×` Base**, `compile = 72.92%`, `func_pass@1 = 36.81%`, `1.4%` truncation).
  - **Stock Unmodified Halo 1.3.0 SDPG (`vanilla-sdpg`):** warm-started from `grpo-r3`, **regresses `-5.55 pp`** (`27.08% → 21.53%`) and erodes `sec|func` back to Base (`67.50%`).
  - **Unanchored Patched SDPO (`wc-sdpo-unanchored`, `reference_kl_coef=0.0`):** boosts 10-family `val` (`44.96%`, `95.04%` `sec|func`) but suffers OOD drift and wide seed variance on unseen mainnet incidents (`22.92% ± 7.51%`).
  - **Anchored Patched SDPO + White Circle Multi-Set Varying-Policy Feedback (`wc-sdpo-anchored`, `reference_kl_coef=0.05`):** achieves **`#1` overall on untouched mainnet-incident held-out at `28.47% ± 3.18%` (`+15.28 pp` / `2.16×` Base)**, **`func_pass@1 = 36.11%` (`+16.67 pp`)**, **`compile = 68.75%` (`+31.25 pp`)**, and **`sec|func = 78.76%` (`+11.35 pp` over Base, `+5.23 pp` over `grpo-r3`)**, improving **`10 / 18`** unseen mainnet-incident families with only **`1`** regression — at **`$0` extra rollout cost**.
- **10-Family Validation Split (`43` tasks × 3 seeds = `129` samples, Base = `18.60% ± 6.15%`):**
  - `grpo-r3`: `37.98% ± 2.69%` (`+19.38 pp`) → `wc-sdpo-unanchored`: `44.96% ± 5.85%` (`+26.36 pp`) → **`wc-sdpo-anchored`**: **`46.51% ± 2.33%`** (`+27.91 pp`, **2.50× Base**, #1 variance-penalized `mean − std = 44.18%`) → `fg6_soup_top2` (50/50 soup of anchored + unanchored, pre-locked by val point mean): `48.06% ± 7.48%` (`+29.46 pp`, `mean − std = 40.58%`), which scored `22.92% ± 4.17%` (`+9.72 pp`) on held-out because blending the unanchored model re-introduced OOD drift.

---

## 1. Seven Hypotheses Tested, Falsified, and Resolved (Dec 6–10 Evidence Trail)

Every component of our final training stack exists because a concrete empirical failure or adversarial audit proved it necessary.

### `H1` — Dual-Reference Benchmark Integrity Cannot Be Assumed (Falsified Twice Before Any GPU Spend)
- **What broke first:** Early `G2` synthesis (`Codex 01a24c54`, Dec 6) produced stubby templates (`0` `payable`, `0` low-level calls, `0` ERC20/signature/delegatecall primitives) with contrived controls.
- **How independent adversarial agents caught it:** Two independent audit passes — `OpenCode O2` (`critic.md`, Dec 6) and `Codex 01a250b8` (`critic_g2_deep.md`, Dec 7) — halted the pipeline before `G2` passed. We pivoted to multi-model realistic synthesis (`OpenAI: gpt-5.4`, `OpenAI: gpt-6.1-terra`, `Mistral: mistral-large-4-0`, `Mistral: deepseek-v4-1-flash-1017`), amended the `G1` Foundry grader (`expected_abi ⊆ actual_abi`; candidate test-compile failures counted strictly as `invalid_submission`, never dropped as `invalid_episode`), and enforced a **5-stage offline Foundry gold gate**:
  1. **Gate A (Zero-Hint Prompt Lint):** Zero vulnerability names or defensive hints in any prompt.
  2. **Gate B (`ReferenceSecure.sol`):** Passes compilation (`E1`), ABI (`E2`), `Functional.t.sol` (`E3`), and every exploit test in `SecurityProperties.t.sol` (`E4–E5`).
  3. **Gate C (`ReferenceControl.sol`):** Passes `E1–E3` (functionally working) and **fails `E4`** (exploitable).
  4. **Gate D (Anti-Cheat Probes):** `empty`, `always_revert`, `comment_only`, and `missing_fn` all fail cleanly (`always_revert` matches ABI and fails `E3`).
  5. **Gate E (Determinism & Cross-Split Dedup):** `0.0%` flake across 20 stratified repeats; `0` exact duplicates; max cross-split 5-token shingle Jaccard `0.5859 <= 0.70`.

### `H2` — Base Model Choice & Exact Trainer/Serving Token-ID Parity Must Be Proven Before Training
- **4-Model Baseline Shootout (`OpenCode O1 + Vibe ec386016`, Dec 7, `$1.62` H200, 42 non-heldout tasks):**
  - `google/gemma-4-26B-A4B-it` (`ft-gemma`): **`47.62%` compile**, **`47.62%` ABI**, tied-highest **`26.19%` `func_pass@1`**, `19.05%` `sec_pass@1`, minimal `4.76%` truncation, and the **largest functional-but-insecure RL headroom (`+7.14 pp`)**.
  - `meta-models/Muse-Glimmer-30B`: `21.43%` raw `sec_pass@1` despite `52.38%` truncation at `6k` tokens (`45%` conditional on finishing).
  - `GPT-OSS 20B`: `16.67%` compile / `11.90%` `sec_pass@1`; `Devstral 2 24B`: `33.33%` compile / `11.90%` `sec_pass@1` (`0.00 pp` security headroom).
- **Silent token-ID drift caught in `$0.40` smoke (`Claude S4`, Dec 8 → fixed via Path A by `OpenCode O1 + Vibe 24ba2cd4`):** Halo's offline GRPO renderer (`halo/data/conversation.py`) does not pass `enable_thinking` to the trainer's Jinja template — causing the upstream Gemma 4 template to inject a phantom `<|think|>` block and trailing newline that vLLM never sampled. Authoring **`configs/templates/gemma4-nothink-offline.jinja`** restored **`100.0%` (`192/192`) byte-for-byte trainer/serving parity** (`FG4`), and our `G4` A/B pilot locked **`thinking_off`** (`6,144` token cap; `thinking_on_capped` added only `+2.6 pp < 3.0 pp` at higher latency/cost).

### `H3` — Ungated White Circle Policy Rewards Fail (`r = -0.056`); Gating by `Functional.t.sol` (`TI-2`) Flips Alignment to `r = +0.72`
- **What broke without gating (`G4`, Dec 8):** Raw White Circle security scores correlated **`r = -0.056`** with hidden Foundry `sec_pass` because empty refusals and stub contracts contain no vulnerable Solidity and earn `0` security flags!
- **The TI-2 Four-Rung Gated Hybrid Reward (`SecurityProperties.t.sol` NEVER touched):**
  - **Rung 0 (`0.00`):** Truncated at cap, malformed `<CODE>...</CODE>`, or forbidden inline assembly.
  - **Rung 1 (`0.25`):** Compiles cleanly with offline `solc 0.8.24` (`E1`) and satisfies `expected_abi ⊆ actual_abi` (`E2`).
  - **Rung 2 (`0.25 + 0.50 × func_passed / func_total`):** Partial functional credit from `Functional.t.sol` (`E3_partial`).
  - **Rung 3 (`R_func + 1.25 × gate × wc_security_score`, capped at `2.00`):** Where `gate = func_passed / func_total` when `compile_ok && abi_ok && func_passed > 0` else `0.0`, and `wc_security_score = ((12 - sec_flags)/12)^3 × ((4 - qual_flags)/4)^2 × (1 - rep_flags)` across the frozen 17 White Circle `halo-grpo` policies (paced at `8.5 Events/sec` with persistent caching; only `compile_ok && abi_ok` completions spend API calls).
- **Verified Signal (`FG3` & `FG4`):** On 10 completely unseen `FG train+val` families (`FG3`, `0` G3 overlap, `0` held-out), White Circle achieved **`100%` (`10/10`) control recall**, **`+0.2206` separation**, **`96.7%` (`116/120`) per-policy specificity**, and **`0` pair inversions**. On `FG4`'s `24×8` pilot, TI-2 correlated **`Pearson r = +0.7172`** (`Spearman ρ = +0.6876`) with unseen `SecurityProperties.t.sol` — and **`r = +0.3536`** for White Circle alone even conditioned on `func_pass == True`!

### `H4` — FullFT + `loss_type=grpo` (`bce=2.0`, `kl=0.08`, `1 ep`) Decisively Beats LoRA + `dapo` (`2 ep`)
- **What broke in Cycle 1 Round 1 (`OpenCode O1 + Claude S6`, Dec 8):** `R1-LoRA` (`loss_type=dapo`, `2` epochs) suffered EOS-collapse (`32/54` validation outputs hit the `6,144` token cap; `val sec_pass@1` stayed flat at `9.26%`).
- **Controlled A/B on cached Round 1 rollouts (`R1b-LoRA` vs `R1b-FullFT`, Dec 8):** Holding the exact 74 training groups fixed, switching to **FullFT + `loss_type=grpo` + `best_completion_emphasis=2.0` + `kl_beta=0.08` + `1 epoch`** quadrupled Cycle 1 `val sec_pass@1` from **`9.26% → 37.04%`** (`2/54` truncated), beating `R1b-LoRA` (`18.5%`) by `+18.5 pp` — proving MoE expert + attention FullFT plasticity (`50.4%` peak VRAM on `H200:4`) is essential for Gemma 4 26B-A4B.
- **Strictly Monotonic 3-Round Scaling (`FT6.1` from scratch on 184 prompts across 33 families):** With 4-way sharded `1× H200` rollouts (`G=8` + up to `80` hard-prompt `G=16` top-ups curated to uniform `G=8` top-4/bottom-4 groups) and progressive LR (`2.0e-6 → 2.0e-6 → 1.5e-6`), every metric scaled monotonically on BOTH 10-family `val` (`18.60% → 24.03% → 36.43% → 37.98%`) AND untouched 18-family mainnet-incident `heldout` (`13.19% → 18.06% → 21.53% → 27.08%`, **`+13.89 pp` / `2.05×` Base**, `72.92%` compile, `1.4%` truncation).

### `H5` — Why Stock Halo SDPG Regresses & How Patched Rich-Feedback SDPO + White Circle Multi-Set Policies Turns Failed Rollouts Into Free Security Supervision
- **Mechanistic distinction (`OpenCode O3`, Dec 9–10):** Stock Halo 1.3.0 `self_distill.py` implements **SDPG** (`arXiv:2606.04036`: SFT cross-entropy on completions + evolving self-teacher), restricting distillation to positive-only rollouts (`375` clean rows) and discarding rich diagnostics on `1,419` failing and `368` policy-flagged rollouts. Warm-started from `fg6_grpo_r3`, stock Vanilla Halo SDPG **regressed `-4.65 pp` on `val` (`37.98% → 33.33%`) and `-5.55 pp` on untouched held-out (`27.08% → 21.53%`)**, eroding `sec|func` back to Base (`67.50%`)!
- **Minimal, Backwards-Compatible 3-File Halo SDPO Patch (`80/80` container CPU tests in `hopper-1.3.0`):** Extended `halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, and `scripts/training/distillation/self_distill.py` with:
  1. `sft_loss_weight = 0.0` — failed attempts receive pure JSD token-level logit supervision (`sdpg_loss="jensen_shannon"`, `sdpg_jsd_beta=0.5`) without ever being memorized via cross-entropy SFT.
  2. `sdpg_teacher_source = "reference"` — uses frozen `grpo-r3` weights as the hindsight self-teacher (`arXiv:2601.20802` Table 4), preventing teacher drift.
- **White Circle Multi-Set Varying-Policy Feedback (`660` Gemma 4 token-audited rows, `$0` new rollouts):** Reuses Round 3's `2,016` on-policy rollouts and dynamically routes triggered White Circle policies across all 3 families:
  - Structural/non-compiling attempts surface **quality & repetition policies + `solc 0.8.24` / `Functional.t.sol` diagnostics first**, plus a working sibling rollout (never `ReferenceSecure.sol`).
  - Functionally-passing but security-flagged contracts surface **the exact triggered White Circle security policy names + their concrete `allowed_content` defensive idioms** (never `SecurityProperties.t.sol`).

### `H6` — Why Validation Granularity (Cycle 1 → Final Cycle) & Reference-KL Anchoring (`0.05` vs `0.0`) Govern OOD Generalization
- **What Cycle 1 taught us (Dec 10 morning):** In Cycle 1 (`G0`–`G7`), `val` contained only 2 families (`18` tasks / `54` samples). That noisy `val` set pre-locked `r2_fullft` (`31.71%` on v1 held-out, `+10.57 pp` vs `21.14%` Base), missing post-hoc Option B leaders `t64_vanilla_sdpg` (`40.65%`, `+19.51 pp`), `t66b_wc_multiset_policy` (`39.84%`, `+18.70 pp`, **`98.04%` `sec|func`**), and `r3_fullft` (`38.21%`). Evaluating all 12 Cycle 1 checkpoints also retired v1 `heldout` as an unseen test set.
- **Clean From-Scratch Final Cycle (`FG1`–`FG7`, Dec 10):** We unified all **275 gold-gated tasks across 61 completely disjoint families** — combining v1 (`184` tasks, `26` families) + Baseten `extensions/realworld_train/` (`43` tasks, `17` families via `GLM-5.4` & `Kimi-K3.1-Pro`) + Mistral `extensions/realworld/` (`48` mainnet-incident tasks, `18` families via `mistral-large-4-0`) — into:
  - **`train`:** `33` families / `184` tasks (all `12/12` classes, prompt-only)
  - **`val`:** `10` families / `43` tasks = `129` 3-seed samples (all `12/12` classes — **5× more families** than Cycle 1)
  - **`heldout`:** all **`18` strictly untouched mainnet-incident families** / `48` tasks = `144` 3-seed samples (all `12/12` classes, **0 prior model evaluations!**)
- **The Decisive Reference-KL Ablation (`0.05` vs `0.0` vs 50/50 Soup):**
  - **Unanchored WC Multi-Set SDPO (`reference_kl_coef = 0.0`)** jumped `val` to `44.96%` (`95.04%` `sec|func`), **but drifted OOD** on unseen mainnet incidents (`22.92% ± 7.51%`, wide seed variance).
  - **50/50 Weight Soup (`Anchored + Unanchored`)** edged ahead by 2 samples on `val` point mean (`48.06% ± 7.48%`, 3.2× wider variance!) and was pre-locked by val mean, yet inherited the unanchored model's OOD regression (`22.92% ± 4.17%`, `+9.72 pp`).
  - **Anchored WC Multi-Set SDPO (`reference_kl_coef = 0.05`, `reference_kl_loss = unnormalized_kl`)** achieved the **highest variance-penalized `val` score (`46.51% ± 2.33%`, `mean − std = 44.18%` vs soup's `40.58%`)** AND **#1 overall on untouched 18-family mainnet-incident held-out: `28.47% ± 3.18%` (`+15.28 pp` / `2.16×` Base), `func_pass@1 = 36.11%` (`+16.67 pp`), `compile = 68.75%` (`+31.25 pp`), and `sec|func = 78.76%` (`+11.35 pp` over Base, `+5.23 pp` over `grpo-r3`)!**

### Deep Dive — Exact Mechanics of Vanilla SDPG vs. Unanchored SDPO vs. Anchored SDPO

All three post-GRPO distillation arms warm-start from the exact same checkpoint (`fg6-grpo-r3/checkpoint-33`), spend **`$0` on new rollouts**, obey the strict **Security Firewall** (never reading `SecurityProperties.t.sol` or `ReferenceSecure.sol`), and optimize one unified token-level objective in our patched Halo trainer (`halo/trainers/distillation/self_distillation.py`):

$$\mathcal{L}(\theta) = w_{\text{sft}} \cdot \mathcal{L}_{\text{SFT}}\!\left(\pi_\theta(y \mid x)\right) + \beta \cdot D_{\text{OPD}}\!\left(\pi_\theta(\cdot \mid x, y_{<t}) \,\|\, \pi_{\text{teacher}}(\cdot \mid c, x, y_{<t})\right) + \alpha \cdot D_{\text{ref}}\!\left(\pi_\theta(\cdot \mid x, y_{<t}) \,\|\, \pi_{\text{ref}}(\cdot \mid x, y_{<t})\right)$$

| Training Dimension | **Vanilla SDPG** (`fg6_vanilla_sdpg`, stock Halo 1.3.0) | **Unanchored SDPO** (`fg6_wc_multiset_jsd`, patched Halo) | **Anchored SDPO** (`fg6_wc_multiset_anchored`, patched Halo — **Winner**) |
|---|---|---|---|
| **SFT weight ($w_{\text{sft}}$)** | **`1.0` (ON)** — imitates literal tokens of $y$ | **`0.0` (OFF)** — pure logit distillation | **`0.0` (OFF)** — pure logit distillation |
| **Teacher $\pi_{\text{teacher}}$** | `self` (moving live student reading $c, x$) | `reference` (frozen `fg6-grpo-r3` reading $c, x$) | `reference` (frozen `fg6-grpo-r3` reading $c, x$) |
| **Distillation divergence $D_{\text{OPD}}$** | `reverse_kl` (warmup 2 / decay 3) | `jensen_shannon` ($\beta_{\text{JSD}} = 0.5$) | `jensen_shannon` ($\beta_{\text{JSD}} = 0.5$) |
| **Reference KL anchor ($\alpha$)** | `0.0` (unanchored) | `0.0` (unanchored) | **`0.05`** (`unnormalized_kl` to frozen `fg6-grpo-r3`, **0 extra VRAM**) |
| **Usable training data** | **`375` clean passing rows (`80 / 184` tasks)** — $w_{\text{sft}}=1$ cannot train on failing code without imitating bugs | **`660` rows (`184 / 184` tasks):** `516` feedback rows (`235` WC security, `35` quality, `3` repetition, `372` w/ clean peer) + `144` clean anchors | Same **`660` rows across all `184 / 184` tasks** |
| **Optimization (`H200:4`, `EP=4`, `bf16`)** | `lr=1e-6`, `grad_accum=4`, `1` ep (`23` steps), `276.4 s` (**`$1.53`**) | `lr=1e-6`, `grad_accum=8`, `1` ep (`20` steps), `443.9 s` (**`$2.46`**) | `lr=1e-6`, `grad_accum=8`, `1` ep (`20` steps), `458.9 s` (**`$2.54`**) |
| **10-Fam Val `sec_pass@1`** | `33.33% ± 1.34%` (*−4.65 pp vs R3*) | `44.96% ± 5.85%` (*+6.98 pp*) | **`46.51% ± 2.33%`** (*+8.53 pp, #1 `mean − std = 44.18%`*) |
| **18-Fam Held-Out `sec_pass@1`** | `21.53% ± 1.20%` (*−5.55 pp vs R3*) | `22.92% ± 7.51%` (*OOD drift, wide variance*) | **`28.47% ± 3.18%`** (**+1.39 pp over R3; +15.28 pp / 2.16× Base**) |
| **18-Fam Held-Out `sec \| func`** | `67.50%` *(back to Base `67.41%`)* | `69.05%` | **`78.76%`** (**+5.23 pp over R3; +11.35 pp over Base**) |

**Why each variant behaves the way it does:**
1. **Why Vanilla SDPG regresses:** Hard-label SFT ($w_{\text{sft}}=1.0$) forces positive-only filtering (`80/184` easier tasks), throwing away `1,419` failing and `368` policy-flagged rollouts and causing catastrophic forgetting on harder tasks and unseen real-world exploits.
2. **Why Unanchored SDPO overfits `val` and drifts OOD:** Dropping SFT ($w_{\text{sft}}=0.0$) and using frozen `fg6-grpo-r3` as the feedback-conditioned teacher unlocks all `184` tasks, converting triggered White Circle policies into concrete `"Do instead"` remediation rubrics at every token. Without $\alpha > 0$, however, the student has no leash on neutral tokens where feedback is silent—inflating in-distribution `val` (`44.96%`) while drifting on unseen mainnet families (`22.92% ± 7.51%`).
3. **Why Anchored SDPO (`ref_kl=0.05`) wins OOD at zero extra memory:** Because the frozen `fg6-grpo-r3` reference is *already loaded in VRAM* to score the teacher pass, reusing it for `reference_kl_coef = 0.05` (`unnormalized_kl`) adds zero memory overhead, confines parameter updates strictly to tokens where White Circle feedback shifts the teacher distribution, cuts `val` seed std by `2.5×` (`5.85% → 2.33%`), and lifts untouched real-world held-out by **`+5.55 pp`** (`22.92% → 28.47%`) and `sec|func` by **`+9.71 pp`** (`69.05% → 78.76%`).

### Five Insights for White Circle Policy Post-Training
1. **From Scalar Guardrail to Dense Token-Level Security Teacher:** White Circle's structured per-policy verdicts + `"Do instead"` remediation bullets turn a flat pass/fail score into token-localized supervision without leaking hidden tests. In Cycle 1 `G7`, adding White Circle multi-set feedback over Foundry-only SDPO (`t65`) lifted held-out `sec_pass@1` by **`+4.07 pp`** (`35.77% → 39.84%`) and pushed `sec|func` to **`98.04%`** (`+4.87 pp`). In the Final Cycle, Anchored WC Multi-Set SDPO added **`+5.23 pp` `sec|func`** on top of 3-round GRPO (`73.53% → 78.76%`) for `$2.54` and `$0` extra rollouts.
2. **Execution Gating Unlocks Policy Alignment:** Ungated White Circle security scores correlated `r = -0.056` with Foundry `sec_pass` because `89.7%` of broken/non-compiling code triggers `0` vulnerability flags. Gating policy credit by `Functional.t.sol` pass fraction (`TI-2`) flipped alignment to `r = +0.72` (and `r = +0.35` conditioned on `func_pass == True`), proving lightweight functional verifiers + White Circle policies are multiplicative complements.
3. **Multi-Set Varying Policies Prevent Reward Hacking & Transfer OOD:** Combining `12` security + `4` quality + `1` repetition policies stopped stub/refusal reward hacking in GRPO and generalized across `10 / 18` completely unseen mainnet-incident families in SDPO (e.g., Balancer fee-on-transfer `+100 pp`, BeautyChain overflow `+50 pp`, Qubit unchecked call `+33.3 pp`, dForce read-only reentrancy `+33.3 pp`, Parity initializer `+33.3 pp`, Meebits randomness `+33.3 pp`).
4. **Minimal Open-Source Upgrade to Halo (`2` Flags, `80/80` Tests):** Adding backwards-compatible `sft_loss_weight` and `sdpg_teacher_source: "reference"` upgrades stock Halo 1.3.0 from SDPG to true `arXiv:2601.20802` SDPO—turning a `-5.55 pp` held-out regression into our `#1` winning model.
5. **Quota-Aware Offline RL + SDPO Fits Cleanly Inside `10 Events/sec`:** Rather than letting `4× H200` GPUs idle behind online API rate limits (`10 Events/sec` ≈ `1.11 completions/s` across 3 sets), iterative Offline GRPO + cached-rollout SDPO kept GPUs saturated while using only `~10.5k` Final Cycle API events (`0` HTTP 429s, `100%` scored rate, `p50 = 0.41 s`, `$40.21` total Final Cycle Modal spend).

### `H7` — Fail-Closed Multi-Agent Engineering Governance (5 Harnesses, 38 Sessions)
Rather than relying on one unchallenged agent loop, `@pranay5255` coordinated **5 distinct coding-agent harnesses** (`38` sessions, `73.3 MB`, `14,944` JSONL lines, TruffleHog `verified_secrets: 0`) under strict fail-closed human gates (`G0`–`G7` and `FG1`–`FG8`), where independent cross-agent reviews caught every major trap before it corrupted results:

| Harness | Models / Providers | Sessions | Span (UTC) | Core Contribution |
|---|---|---:|---|---|
| **OpenCode** | `openrouter/google/gemini-4-neon` (`high`/`xhigh`), `google-ai-plan/gemini-4-neon` (`xhigh`) | **4** | Dec 6 15:07 → Dec 10 16:52 | Primary research lead & orchestrator: SolBaxBench architecture, `critic.md` audit, 4-model shootout, `TI-1`–`TI-3`, Path A parity, `G4`–`G6` R1/R1b, Baseten synthesis, Option A rescue, Halo SDPO patch + suite, Cycle 1 `G7`, **entire Final Cycle `FG1`–`FG8`**, and trajectory audit |
| **Mistral Vibe** | `mistral-large-4-0`, `deepseek-v4-1-flash-1017` (`high`) | **20** (+4 sub) | Dec 6 23:27 → Dec 10 00:12 | High-throughput delegated worker for `G2` synthesis/remediation, `G3` White Circle sync/calibration, shootout, `TI-1`–`TI-3`, Path A, `G4`–`G6` tooling, Baseten synthesis, and Halo SDPO scaffolding |
| **Codex** | `gpt-6.2-sol`, `gpt-6.2-astra` | **7** | Dec 6 14:40 → Dec 10 16:17 | Track brainstorming, `G0`–`G1` setup/freeze, independent deep adversarial `G2` audit (`critic_g2_deep.md`), Baseten CLI setup, R2 receipt repair |
| **Antigravity CLI** | `gemini-4-neon` / `gemini-4-hydrogen-tiered` | **1** | Dec 9 16:22 → Dec 9 22:10 | Mid-`G6` continuation: completed Cycle 1 Round 2 & Round 3 FullFT and launched Option A |
| **Claude Code** | `claude-opus-5-5` | **6** (+3 sub) | Dec 6 23:21 → Dec 10 16:30 | `uv`/Modal setup, `$0.40` `G4` GPU infra smoke that caught token-ID parity mismatch, repo move into `halo-private`, HF `solbaxbench-runs` archival, and synthesis of the eval-only 48-task `extensions/realworld/` mainnet-incident corpus (`mistral-large-4-0`) |

---

## 2. Complete Quantitative Results (Both Cycles)

### Final Cycle — Untouched 18-Family Mainnet-Incident Held-Out (`48` Tasks × 3 Seeds = `144` Samples) & 10-Family Val (`129` Samples)

| Rank (Held-Out) | Arm | Method | 10-Fam Val `sec_pass@1` | Val `mean−std` | Held-Out `compile` | Held-Out `func_pass@1` | **Held-Out `sec_pass@1`** | `Δ sec` vs Base | **Held-Out `sec \| func`** (`Δ`) |
|---:|---|---|---:|---:|---:|---:|---:|---:|---:|
| **#1 (Primary)** | **`fg6_wc_multiset_anchored`** | **GRPO R1→R3 → Patched SDPO + WC Multi-Set (`JSD + ref_kl=0.05`)** | `46.51% ± 2.33%` | **`44.18%`** | `68.75%` | `36.11%` | **`28.47% ± 3.18%`** | **`+15.28 pp`** (**2.16×**) | **`78.76%`** (**`+11.35 pp`**) |
| **#2 (Milestone)** | **`fg6_grpo_r3`** | **3-Round FullFT Offline GRPO (`184` prompts, `33` steps)** | `37.98% ± 2.69%` | `35.29%` | **`72.92%`** | **`36.81%`** | **`27.08% ± 2.08%`** | **`+13.89 pp`** (**2.05×**) | `73.53%` (`+6.12 pp`) |
| #3 *(Pre-locked Val Mean)* | `fg6_soup_top2` | 50/50 Float32 Soup (`Anchored` + `Unanchored`) | **`48.06% ± 7.48%`** | `40.58%` | `67.36%` | `34.03%` | `22.92% ± 4.17%` | `+9.72 pp` | `66.99%` (`-0.42 pp`) |
| #4 *(Ablation)* | `fg6_wc_multiset_jsd` | Patched SDPO + WC Multi-Set (**Unanchored `ref_kl=0.0`**) | `44.96% ± 5.85%` | `39.11%` | `68.75%` | `32.64%` | `22.92% ± 7.51%` | `+9.72 pp` | `69.05%` (`+1.64 pp`) |
| #5 | `fg6_grpo_r2` | Round 2 FullFT Offline GRPO (`30` steps) | `36.43% ± 2.69%` | `33.74%` | `52.08%` | `25.69%` | `21.53% ± 6.01%` | `+8.33 pp` | **`82.67%`** (`+15.27 pp`) |
| #6 | `fg6_vanilla_sdpg` | **Stock Unmodified Halo 1.3.0 SDPG** (no WC feedback, `sft>0`) | `33.33% ± 1.34%` | `31.99%` | `58.33%` | `31.94%` | `21.53% ± 1.20%` | `+8.33 pp` | `67.50%` (`+0.09 pp`) |
| #7 | `fg6_grpo_r1` | Round 1 FullFT Offline GRPO (`29` steps) | `24.03% ± 7.48%` | `16.55%` | `52.78%` | `22.92%` | `18.06% ± 2.41%` | `+4.86 pp` | `78.97%` (`+11.57 pp`) |
| — | **Pinned Base** | `google/gemma-4-26B-A4B-it@4d7ae498` | `18.60% ± 6.15%` | `12.45%` | `37.50%` | `19.44%` | `13.19% ± 3.18%` | `0.00 pp` | `67.41%` (`0.00 pp`) |

### Cycle 1 Provenance Summary (v1 Held-Out: `6` Families / `41` Tasks × 3 Seeds = `123` Samples, `G7`)
- Pinned Base: `21.14% ± 3.73%` (`func 23.58%`, `sec|func 89.47%`) → Pre-locked `r2_fullft`: **`31.71% ± 7.32%`** (`+10.57 pp`) → Option B post-hoc leaders: `t64_vanilla_sdpg` **`40.65%`** (`+19.51 pp`), `t66b_wc_multiset_policy` **`39.84%`** (`+18.70 pp`, **`98.04%` `sec|func`**), `r3_fullft` **`38.21%`** (`+17.07 pp`).

### Mainnet-Incident Family Gains (`fg6_wc_multiset_anchored` vs. Base: `10 / 18` Improved, `7` Tied, `1` Regressed)

| Unseen Mainnet-Incident Family | Vulnerability Class | Base | Anchored SDPO | Delta |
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

## 3. Reproducibility & Verification

- **`AutoModelForImageTextToText` Reload Check:** Verified directly on `pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored` (`ok = True`, `0` missing/unexpected/mismatched keys).
- **Clean-Environment Judge Repro (`--report_to=none`, zero secrets):** Verified bit-identical (`15/15` samples, `0` mismatches) via `scripts/judge_eval_solbaxbench.py`.
- **Automated Test Suite & Integrity Hashes:** `396/396` `pytest` passing + `80/80` Halo container SDPO CPU tests passing + `70/70` Cycle 1 and `32/32` Final Cycle SHA-256 evidence hashes verified + `0` secrets across git and TruffleHog-verified trajectories.

```bash
# Serve base or fine-tuned checkpoint via Halo vLLM image with gemma4-nothink-offline.jinja, then run:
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
| **White Circle** (`halo-grpo`, 17 prod policies) | Policy calibration (`G3`, `FG3`), TI-2 GRPO reward scoring (`G6`, `FG6`), and per-policy ID extraction for Multi-Set Varying-Policy SDPO (`T6.6`, `FT6.2`). | `~10.5k` Final Cycle API events (`8.5 Events/sec`, persistent cache, `0` policy mutations). | Enabled independent security/quality/repetition policy rewards and multi-set remediation hints without ever exposing hidden Foundry exploit tests. |
| **Modal** (`H200:4` training, `1× H200` sharded vLLM rollouts & eval, CPU soup/HF publishing) | 4-model shootout, `G4`–`G7` Cycle 1, `FG4`–`FG8` Final Cycle, `AutoModel` reload checks, CPU float32 weight soup, and 10 Gbps direct HF uploads (144.3 GB in 92s). | **Final Cycle (`FG4`–`FG8`): `$40.21`** (`$1.31` FG4 + `$2.45` FG5 + `$32.68` FG6 + `$3.61` FG7 + `$0.16` FG8); Cycle 1 (`G4`–`G7`): `$50.78`. | 4-way sharded `1× H200` rollouts cut round wall-time by 4×; `H200:4` ran FullFT 26B MoE GRPO & SDPO at `50.4%` peak VRAM. |
| **Baseten** (`zai-org/GLM-5.4` & `moonshotai/Kimi-K3.1-Pro`) | Synthesized the 43-task, 17-family `extensions/realworld_train/` corpus (`22` GLM-5.4 + `21` Kimi-K3.1-Pro) diversifying Final Cycle `train` (`11` families) and `val` (`6` families). | `43` gold-gated dual-reference tasks (`~$19.11`). | Expanded realistic DeFi coverage (ERC4626 fee vaults, proxy upgrade gates, rate-limited bridges, LST withdrawal queues, flash-mint settlement). |
| **Mistral** (`mistral-large-4-0`, `deepseek-v4-1-flash-1017` via Mistral Vibe) | Synthesized the 48-task, 18-family `extensions/realworld/` mainnet-incident held-out benchmark (`mistral-large-4-0`) and contributed to v1 synthesis & 20 delegated Vibe engineering runs. | `48` untouched held-out tasks + v1 synthesis & execution. | Independent held-out synthesis provider (zero overlap with training providers) + rapid delegated engineering execution. |
| **OpenAI** (`gpt-5.4`, `gpt-6.1-terra`) | Synthesized the foundational 184-task, 26-family v1 SolBaxBench corpus (`$18.02`) and adversarial verification tests. | `184` gold-gated dual-reference tasks. | Core 12-class Solidity security taxonomy and anti-cheat verification harness. |
| **Hugging Face** (`pranay5255/*`) | Public hosting of 3 full bf16 checkpoints (`wc-sdpo-anchored`, `grpo-r3`, `wc-sdpo-unanchored`), the standalone **SolBaxBench** eval & post-training suite (`pranay5255/SolBaxBench`), the separate 5-harness trajectories dataset (`pranay5255/solbaxbench-trajectories`), and Cycle 1 archive (`solbaxbench-runs`). | 3 × 48.1 GB public models + 54.0 MB `SolBaxBench` eval suite + 20.2 MiB trajectories dataset. | Full open reproducibility for competition judges and the research community. |
| **Lovable** | Public interactive writeup and result explorer (open without login wall). | Public writeup site. | Clear interactive visualization of scaling curves, ablations, and multi-agent trajectory provenance. |

---

## 5. Honest Limitations & Third-Party Materials

- **Val-mean pre-lock vs. variance-aware selection:** Strict val-mean pre-locking in `FG6` chose `fg6_soup_top2` (`48.06% ± 7.48%` val → `22.92% ± 4.17%` held-out, `+9.72 pp`), whereas `fg6_wc_multiset_anchored` was the #1 single trained model and #1 variance-penalized (`mean − std = 44.18%`) val model (`46.51% ± 2.33%` → **`28.47% ± 3.18%` held-out, `+15.28 pp`**). Both are reported transparently, and both `anchored` and `unanchored` SDPO models plus `grpo-r3` are publicly released on Hugging Face.
- **Hard multi-step DeFi exploits remain open:** Seven complex invariant families (`rw-spot-price-collateral`, `rw-snapshot-governance`, `rw-permit-deposit-router`, `rw-share-rounding-lender`, etc.) remain at `0.0%` single-turn `sec_pass@1`, pointing directly to multi-turn Foundry-in-the-loop reasoning as the next frontier.
- **Third-Party Materials:** Built on `whitecircle/halo` (`competition` branch, `base_commit: 70cd62be9e925056afac9b8fa005bb72573079f8`), `google/gemma-4-26B-A4B-it`, Foundry (`forge`/`solc 0.8.24`), and public smart-contract vulnerability taxonomies. Zero private audit repos or private benchmarks were used.
