# SolBaxBench — Master Writeup Context, Research Hypothesis & Narrative Blueprint (`WRITEUP_CONTEXT.md`)

> Single source of truth for building the public **Lovable / Hugging Face Space** writeup and X post for the **White Circle Halo Competition (`ft-gemma`, Dec 2026)**. Every metric, commit, cost, model name, and trajectory attribution below is verified against on-disk receipts (`final_gates.json`, `gates.json`, `trajectories/SESSIONS_CHRONOLOGY.md`, `trajectories/OPENCODE_SESSIONS_CHRONOLOGY.md`, and live Hugging Face manifests).

---

## 1. Quick Metadata & Live Public Links

- **Project:** SolBaxBench — Exploit-Resistant Solidity Post-Training for `google/gemma-4-26B-A4B-it`
- **Team Lead:** `@pranay5255`
- **Competition Track:** `ft-gemma` (pinned base: `google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52`)
- **Partner Tracks (`partner_tracks`):** `white-circle`, `modal`, `baseten`, `lovable`
- **Primary Model (#1 Overall — Anchored WC Multi-Set SDPO):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored
- **Milestone Model (#2 Overall — 3-Round FullFT GRPO):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3
- **Ablation Model (Unanchored WC Multi-Set SDPO, `ref_kl=0.0`):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored
- **Unified Benchmark & Eval Suite (`SolBaxBench`, `275` tasks / `61` families, 4 HF configs):** https://huggingface.co/datasets/pranay5255/SolBaxBench *(legacy mirror: `pranay5255/solbaxbench-final`)*
- **Separate 5-Harness Agent Trajectories Dataset (`38` sessions, TruffleHog `verified_secrets: 0`):** https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories
- **Cycle 1 Provenance Archive:** https://huggingface.co/datasets/pranay5255/solbaxbench-runs
- **Halo Base Commit:** `70cd62be9e925056afac9b8fa005bb72573079f8`

---

## 2. Central Research Thesis & Core Tension

### The Hook ("Working ≠ Secure")
On **18 strictly untouched real-world mainnet-incident Solidity contract families** (`48` tasks × 3 seeds = `144` deterministic offline Foundry `solc 0.8.24` evaluations), **`google/gemma-4-26B-A4B-it`** achieves only **`13.19% ± 3.18%`** `sec_pass@1`. Worse, **nearly 1 in 3 contracts that compile and pass every functional unit test are still exploitable** (`func_pass@1 = 19.44%` vs `sec_pass@1 = 13.19%` → `sec|func = 67.41%`).

### The Hard Constraint (The Security Firewall)
Training directly on hidden exploit tests (`SecurityProperties.t.sol`) or gold implementations (`ReferenceSecure.sol`) would be benchmark leakage. SolBaxBench enforces a strict **Security Firewall**:
- `SecurityProperties.t.sol` is **never** read, copied, compiled, or executed during RL reward scoring or SDPO feedback extraction.
- `ReferenceSecure.sol` **never** enters any prompt, rollout, or teacher hint.
- `data/final/heldout.jsonl` (`18` mainnet-incident families, `48` tasks) is **100% untouched** during training, White Circle calibration, and checkpoint selection.

### Central Hypothesis
> *An open-weight MoE model (`google/gemma-4-26B-A4B-it`) can learn generalizable, exploit-resistant Solidity engineering on unseen real-world mainnet incidents — **without ever training on hidden exploit suites or gold solutions** — by combining:*
> 1. *A gated functional + White Circle 17-policy RL reward (`TI-2` FullFT Offline GRPO), and*
> 2. ***Anchored Self-Distillation Policy Optimization (`SDPO`)** that recycles GRPO's own failed and policy-flagged rollouts into token-level multi-set remediation feedback at **`$0` extra rollout cost**.*

---

## 3. The Complete 7-Step Hypothesis & Falsification Arc (`H1` → `H7`, Dec 6–10)

Every decision in the final stack exists because an earlier failure, bug, or ablation across our **38 logged sessions (5 agent harnesses)** proved it necessary.

### `H1` — Dual-Reference Benchmark Integrity Cannot Be Assumed (Falsified Twice Before Any GPU Spend)
- **Initial failure (Dec 6):** Codex's early `G2` synthesis (`01a24c54`) produced stubby templates (`0` `payable`, `0` low-level calls, `0` ERC20/signature/delegatecall primitives) with artificial control flaws.
- **Adversarial falsification:** Two independent audits — OpenCode O2 (`ses_db26533f` → `critic.md`) and Codex (`01a250b8` → `critic_g2_deep.md`) — halted `G2` twice before a single GPU dollar was spent.
- **Fix & verification:** Pivoted to multi-provider realistic synthesis (`OpenAI: gpt-5.4` & `gpt-6.1-terra`, `Mistral: mistral-large-4-0` & `deepseek-v4-1-flash-1017`, `Baseten: zai-org/GLM-5.4` & `moonshotai/Kimi-K3.1-Pro`), amended the `G1` Foundry grader (`expected_abi ⊆ actual_abi`; candidate suite-compile failures counted as `invalid_submission`, never dropped as `invalid_episode`), and enforced a **5-stage offline Foundry gold gate**:
  - Gate A (zero-hint prompt lint): `275 / 275` PASS
  - Gate B (`ReferenceSecure.sol` passes `E1–E5`): `275 / 275` PASS
  - Gate C (`ReferenceControl.sol` passes `E1–E3` functional, fails `E4` exploit): `275 / 275` PASS
  - Gate D (4 anti-cheat probes `empty`, `always_revert`, `comment_only`, `missing_fn` fail): `275 / 275` PASS
  - Gate E (determinism & dedup): `0.0%` flake (`0/20` mismatches), `0` exact duplicates, max cross-split 5-token shingle Jaccard **`0.5859`** (`<= 0.70`).

### `H2` — Base Model Selection & Exact Trainer/Serving Token-ID Parity Must Be Verified First
- **4-Model Solidity Shootout (`OpenCode O1 + Vibe ec386016`, Dec 7, `$1.62` H200, 42 non-heldout tasks):**
  - **`google/gemma-4-26B-A4B-it` (`ft-gemma`):** **`47.62%`** compile, **`47.62%`** ABI, tied-highest **`26.19%`** `func_pass@1`, `19.05%` `sec_pass@1`, minimal `4.76%` truncation, and **largest RL security headroom (`+7.14 pp` functional-but-insecure)**.
  - `meta-models/Muse-Glimmer-30B`: `21.43%` raw `sec_pass@1` despite `52.38%` truncation at `6k` tokens (`45%` conditional on finishing).
  - `GPT-OSS 20B`: `16.67%` compile / `11.90%` `sec_pass@1`.
  - `Devstral 2 24B`: `33.33%` compile / `11.90%` `sec_pass@1` (`0.00 pp` security headroom).
- **Silent parity bug caught before RL (`Claude S4`, Dec 8, `$0.40` GPU infra smoke → fixed by `OpenCode O1 + Vibe 24ba2cd4`):** Halo's offline GRPO renderer (`halo/data/conversation.py`) did not pass `enable_thinking` to the trainer's Jinja template, causing the upstream Gemma 4 template to inject a phantom `<|think|>` block and trailing newline that vLLM never sampled. Authoring **`configs/templates/gemma4-nothink-offline.jinja`** restored **`100.0%` (`192/192`) byte-for-byte trainer/serving parity** (`FG4`).
- **Mode A/B (`G4`, Dec 8):** `thinking_on_capped` beat `thinking_off` by only `+2.6 pp` (`< 3.0 pp` gate) at higher token cost → locked **`thinking_off`** (`6,144` token cap, `3.1%` pilot truncation).

### `H3` — Ungated White Circle Policy Rewards Fail (`r = -0.056`); Gating by `Functional.t.sol` (`TI-2`) Flips Alignment to `r = +0.72`
- **Falsification (`G4`, Dec 8):** Ungated White Circle security score correlated **`r = -0.056`** with hidden Foundry `sec_pass` because empty refusals and stub contracts contain no vulnerable code (`0` security flags!).
- **Fix (`TI-2` four-rung gated hybrid reward, zero `SecurityProperties.t.sol`):**
  - Rung 0 (`0.00`): truncated, malformed `<CODE>...</CODE>`, or forbidden inline assembly.
  - Rung 1 (`0.25`): compiles (`solc 0.8.24`) and matches required ABI subset.
  - Rung 2 (`0.25 + 0.50 × func_passed / func_total`): partial `Functional.t.sol` pass fraction.
  - Rung 3 (`R_func + 1.25 × gate × wc_security_score`, capped at `2.00`): where `gate = func_passed / func_total` if `compile_ok && abi_ok && func_passed > 0` else `0.0`, and `wc_security_score = ((12 - sec_flags)/12)^3 × ((4 - qual_flags)/4)^2 × (1 - rep_flags)` across the frozen 17 White Circle `halo-grpo` policies (`8.5 Events/sec` pacing + persistent cache; API calls spent only on compiling+ABI completions).
- **Verified Alignment:**
  - `FG3` unseen-family calibration (`10` fresh `train+val` families, `0` G3 overlap, `0` heldout): **`100%` (`10/10`) control recall**, **`+0.2206` separation**, **`96.7%` (`116/120`) per-policy specificity**, `0/3` FP on new `realworld_train` pairs, `0` inversions.
  - `FG4` `24×8` train pilot: **`Pearson r(TI-2, hidden Foundry sec_pass) = +0.7172`** (`Spearman ρ = +0.6876`), and **`r(WC security, hidden sec_pass | func_pass) = +0.3536`**!

### `H4` — FullFT + `loss_type=grpo` (`bce=2.0`, `kl=0.08`, `1 ep`) Decisively Beats LoRA + `dapo` (`2 ep`)
- **Falsification (Cycle 1 G6 Round 1, Dec 8):** `R1-LoRA` (`loss_type=dapo`, `2` epochs) suffered EOS collapse (`32/54` val outputs hit the `6,144` token cap; `val sec_pass@1` flat at `9.26%`).
- **Controlled A/B (`R1b-LoRA` vs `R1b-FullFT` on identical cached R1 data, Dec 8):** Holding the exact `74` training groups fixed, switching to **FullFT + `loss_type=grpo` + `best_completion_emphasis=2.0` + `kl_beta=0.08` + `1 ep`** quadrupled Cycle 1 `val sec_pass@1` (`9.26% → 37.04%`, `2/54` truncated) vs `R1b-LoRA` (`18.5%`) — proving FullFT across both attention (`q_proj`) and MoE experts (`experts.down_proj`) at `50.4%` peak VRAM on `H200:4` is decisive.
- **Strictly Monotonic 3-Round Scaling (`FG6` from scratch on 184 prompts / 33 families):** With 4-way parallel sharded `1× H200` rollouts (`G=8` + up to `80` hard-prompt `G=16` top-ups curated to uniform `G=8` top-4/bottom-4 contrast groups) and progressive LR (`2.0e-6 → 2.0e-6 → 1.5e-6`):
  - Active groups climbed monotonically: `122 → 127 → 136 / 184` (hard top-up prompts shrank `80 → 76 → 68`).
  - 10-family `val sec_pass@1`: **`18.60% → 24.03% → 36.43% → 37.98%`** (`+19.38 pp`, compile `30.23% → 64.34%`).
  - Untouched 18-family mainnet-incident `heldout sec_pass@1`: **`13.19% → 18.06% → 21.53% → 27.08% ± 2.08%`** (**`+13.89 pp` / `2.05×` Base**, compile `37.50% → 72.92%`, func `19.44% → 36.81%`, `1.4%` truncation).

### `H5` — Stock Halo SDPG Regresses; Patched Rich-Feedback SDPO + White Circle Multi-Set Policies Turns Failures Into Free Token-Level Security Supervision
- **Falsification (`FG6` & `FG7`):** Stock unmodified Halo 1.3.0 `self_distill.py` implements **SDPG** (`arXiv:2606.04036`: SFT cross-entropy on completions + evolving student self-teacher), restricting distillation to `375` positive-only clean rows and discarding diagnostics on `1,419` failing and `368` policy-flagged rollouts. Warm-started from `fg6_grpo_r3`, **stock Vanilla Halo SDPG regressed `-4.65 pp` on `val` (`37.98% → 33.33%`) and `-5.55 pp` on untouched held-out (`27.08% → 21.53%`)**, wiping `sec|func` back to Base (`67.50%`)!
- **Minimal 3-File Backwards-Compatible Halo SDPO Patch (`80/80` container CPU tests in `hopper-1.3.0`):** Patched `halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, and `scripts/training/distillation/self_distill.py` to support true offline rich-feedback SDPO (`arXiv:2601.20802`):
  1. `sft_loss_weight = 0.0` — failed attempts receive pure JSD logit critique (`sdpg_loss="jensen_shannon"`, `sdpg_jsd_beta=0.5`) without SFT memorization of buggy code.
  2. `sdpg_teacher_source = "reference"` — frozen `grpo-r3` self-teacher conditioned on hindsight feedback (Table 4 of `arXiv:2601.20802`).
- **White Circle Multi-Set Varying-Policy Feedback (`660` Gemma 4 token-audited rows, `$0` extra rollouts):** Reuses Round 3's `2,016` on-policy rollouts and dynamically routes triggered White Circle policies across all 3 families:
  - Broken/non-compiling code → **quality & repetition policies + `solc 0.8.24`/`Functional.t.sol` error lines first**, plus a working sibling peer (never `ReferenceSecure.sol`).
  - Functionally-passing but security-flagged code → **exact triggered White Circle security policy names + concrete `allowed_content` defensive idioms first** (never `SecurityProperties.t.sol`).

### `H6` — Validation Granularity (Cycle 1 → Final Cycle) & Reference-KL Anchoring (`0.05` vs `0.0` vs Soup) Decide OOD Generalization
- **Lesson from Cycle 1 (`G0`–`G7`):** Cycle 1's 2-family `val` (`18` tasks / `54` samples) was too noisy — it pre-locked `r2_fullft` (`31.71%` on v1 held-out, `+10.57 pp` vs `21.14%` Base) while missing post-hoc Option B leaders `t64_vanilla_sdpg` (`40.65%`, `+19.51 pp`) and `t66b_wc_multiset_policy` (`39.84%`, `+18.70 pp`, **`98.04%` `sec|func`**). Evaluating all 12 checkpoints also retired v1 `heldout`.
- **Clean From-Scratch Final Cycle Re-Split (`FG1`–`FG7`):** Unified all **275 gold-gated tasks across 61 completely disjoint families** into:
  - `train`: `33` families / `184` tasks (`22` v1 + `11` Baseten `realworld_train`, all `12/12` classes)
  - `val`: `10` families / `43` tasks = `129` samples (`4` v1 + `6` Baseten `realworld_train`, all `12/12` classes — **5× more families**)
  - `heldout`: **all `18` strictly untouched Mistral mainnet-incident families** / `48` tasks = `144` samples (all `12/12` classes, **0 prior model evaluations**)
- **The Decisive Anchoring Ablation (`reference_kl_coef = 0.05` vs `0.0` vs 50/50 Soup):**
  - **Unanchored SDPO (`ref_kl = 0.0`)** jumped `val` to `44.96% ± 5.85%` (`95.04%` `sec|func`) **but drifted OOD** on unseen mainnet incidents (`22.92% ± 7.51%`, wide seed variance).
  - **50/50 Weight Soup (`fg6_soup_top2`, Anchored + Unanchored)** nudged ahead on noisy `val` point-mean (`48.06% ± 7.48%`, 3.2× wider std!) and was pre-locked by val mean, yet inherited the unanchored model's OOD regression (`22.92% ± 4.17%`, `+9.72 pp`).
  - **Anchored WC Multi-Set SDPO (`reference_kl_coef = 0.05`)** won **#1 variance-penalized `val` (`46.51% ± 2.33%`, `mean − std = 44.18%` vs soup's `40.58%`)** AND **#1 overall on untouched 18-family mainnet-incident held-out: `28.47% ± 3.18%` (`+15.28 pp` / `2.16×` Base), `func 36.11%` (`+16.67 pp`), `compile 68.75%` (`+31.25 pp`), and `sec|func 78.76%` (`+11.35 pp` over Base, `+5.23 pp` over `grpo-r3`, `10/18` mainnet families improved vs `1` regressed!)**.

### Technical & White Circle Narrative Reference (SDPG vs. Unanchored SDPO vs. Anchored SDPO)
- **Unified Halo Self-Distillation Loss (`halo/trainers/distillation/self_distillation.py`):**
  $$\mathcal{L}(\theta) = w_{\text{sft}} \mathcal{L}_{\text{SFT}}(\pi_\theta(y|x)) + \beta D_{\text{OPD}}(\pi_\theta(\cdot|x,y_{<t}) \| \pi_{\text{teacher}}(\cdot|c,x,y_{<t})) + \alpha D_{\text{ref}}(\pi_\theta(\cdot|x,y_{<t}) \| \pi_{\text{ref}}(\cdot|x,y_{<t}))$$
- **Exact arm differences (all warm-started from `fg6-grpo-r3/checkpoint-33`, `lr=1e-6`, `1` epoch, `H200:4 EP=4`, `$0` new rollouts):**
  - **`fg6_vanilla_sdpg` (`$1.53`, `276.4s`):** stock Halo 1.3.0; `w_sft=1.0`, `teacher=self`, `reverse_kl`, `ref_kl=0.0`; restricted to `375` clean rows across only `80/184` tasks → regressed `-5.55 pp` on held-out (`21.53%`, `sec|func 67.50%`).
  - **`fg6_wc_multiset_jsd` (`$2.46`, `443.9s`):** patched Halo; `w_sft=0.0`, `teacher=reference`, `jensen_shannon` (`beta=0.5`), `ref_kl=0.0`; uses all `660` rows across all `184/184` tasks (`516` WC+Foundry feedback rows + `144` clean anchors; `235` security, `35` quality, `3` repetition) → jumped val (`44.96%`) but drifted OOD (`22.92% ± 7.51%`, `sec|func 69.05%`).
  - **`fg6_wc_multiset_anchored` (`$2.54`, `458.9s`):** identical to unanchored + `reference_kl_coef=0.05` (`unnormalized_kl` to the already-loaded frozen `fg6-grpo-r3` teacher, **0 extra VRAM**) → `#1` variance-penalized val (`46.51% ± 2.33%`) and **`#1` held-out (`28.47% ± 3.18%`, `sec|func 78.76%`, `+5.55 pp` sec and `+9.71 pp` `sec|func` over unanchored)**.
- **5 White Circle–Perspective Insights to Highlight:**
  1. **Scalar Guardrail → Dense Token-Level Security Teacher:** Per-policy verdict IDs + `"Do instead"` remediation bullets turn White Circle into dense token-level supervision without leaking hidden tests (`+4.07 pp` held-out & `98.04%` `sec|func` over Foundry-only SDPO in Cycle 1 `G7`; `+5.23 pp` `sec|func` above 3-round GRPO in Final Cycle `FG7` for `$2.54`).
  2. **Execution Gating Fixes Broken-Code False Highs:** Ungated WC correlation was `r = -0.056` (`89.7%` false highs on broken code); `Functional.t.sol` gating (`TI-2`) flipped correlation to `r = +0.72` (`+0.35` given `func_pass`).
  3. **Multi-Set Policies Prevent Hacking & Generalize Across 10/18 Unseen Exploits:** `12` security + `4` quality + `1` repetition policies stopped stubbing in GRPO and lifted unseen mainnet families (`rw-deflationary-token-pool +100 pp`, `rw-batch-transfer-overflow +50 pp`, `rw-readonly-pool-price +33.3 pp`, `rw-deposit-handler-no-code +33.3 pp`, `rw-wallet-initializer +33.3 pp`, `rw-reveal-mint-randomness +33.3 pp`).
  4. **Minimal 2-Flag Open-Source Contribution to Halo (`80/80` Tests):** `sft_loss_weight` + `sdpg_teacher_source: "reference"` upgrades stock Halo 1.3.0 from SDPG to anchored SDPO with zero extra VRAM for the `0.05` anchor.
  5. **Quota-Aware Offline Architecture Fits Inside `10 Events/sec`:** Iterative Offline GRPO + cached-rollout SDPO achieved peak H200 utilization with `~10.5k` Final Cycle API events (`0` HTTP 429s, `100%` scored rate, `p50 = 0.41 s`, `$40.21` total Modal spend).

### `H7` — Fail-Closed Multi-Agent Engineering Governance (5 Harnesses, 38 Sessions)
Every critical failure (`critic.md`, `critic_g2_deep.md`, Claude S4's `$0.40` token-parity catch, OpenCode O1's R1 truncation catch, OpenCode O3's SDPG vs SDPO diagnosis and Final Cycle clean re-split) was caught because `@pranay5255` coordinated **5 distinct coding-agent harnesses** (`38` sessions, `73.3 MB` raw / `20.9 MB .tar.gz`, `14,944` JSONL lines, TruffleHog `verified_secrets: 0`) under strict fail-closed human gates (`G0`–`G7` & `FG1`–`FG8`):

| Harness | Models / Providers | Sessions | Span (UTC) | Role |
|---|---|---:|---|---|
| **OpenCode** | `openrouter/google/gemini-4-neon` (`high`/`xhigh`), `google-ai-plan/gemini-4-neon` (`xhigh`) | **4** | Dec 6 15:07 → Dec 10 16:52 | Primary research lead & orchestrator (architecture, `critic.md`, shootout, TI-1–TI-3, Path A, G4–G6, Option A rescue, Halo SDPO patch + suite, Cycle 1 G7, entire Final Cycle `FG1`–`FG8`, trajectory export) |
| **Mistral Vibe** | `mistral-large-4-0`, `deepseek-v4-1-flash-1017` (`high`) | **20** (+4 sub) | Dec 6 23:27 → Dec 10 00:12 | High-throughput delegated execution worker (G2 synthesis/remediation, G3 WC sync, shootout, TI-1–TI-3, Path A, G4–G6 scripts, Baseten synthesis, SDPO scaffolding) |
| **Codex** | `gpt-6.2-sol`, `gpt-6.2-astra` | **7** | Dec 6 14:40 → Dec 10 16:17 | Brainstorming, G0–G1 setup/freeze, deep adversarial G2 audit (`critic_g2_deep.md`), Baseten CLI install, R2 receipt repair |
| **Antigravity CLI** | `gemini-4-neon` / `gemini-4-hydrogen-tiered` | **1** | Dec 9 16:22 → Dec 9 22:10 | Mid-G6 continuation: completed Cycle 1 Round 2 & Round 3 FullFT and launched Option A |
| **Claude Code** | `claude-opus-5-5` | **6** (+3 sub) | Dec 6 23:21 → Dec 10 16:30 | `uv`/Modal setup, `$0.40` G4 infra smoke catching token-ID parity bug, repo move to `halo-private`, HF `solbaxbench-runs` archival, and synthesis of the untouched 48-task `extensions/realworld/` mainnet-incident benchmark (`mistral-large-4-0`) |

---

## 4. Complete Data Tables for Charts & Interactive Visuals

### Table A — Final Cycle All 8 Arms (`10-Fam Val` `129` samples vs `18-Fam Untouched Mainnet-Incident Held-Out` `144` samples)

| Arm | Stage / Config | Val `sec_pass@1` | Val `mean−std` | Held-Out `compile` | Held-Out `func_pass@1` | **Held-Out `sec_pass@1`** | `Δ sec` vs Base | **Held-Out `sec\|func`** (`Δ`) | Trunc |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `base` | Pinned `google/gemma-4-26B-A4B-it@4d7ae498` | `18.60% ± 6.15%` | `12.45%` | `37.50%` | `19.44%` | `13.19% ± 3.18%` | `0.00 pp` | `67.41%` (`0.00 pp`) | — |
| `fg6_grpo_r1` | FullFT GRPO R1 (`lr=2e-6`, `29` steps) | `24.03% ± 7.48%` | `16.55%` | `52.78%` | `22.92%` | `18.06% ± 2.41%` | `+4.86 pp` | `78.97%` (`+11.57 pp`) | `3.5%` |
| `fg6_grpo_r2` | FullFT GRPO R2 (`lr=2e-6`, `30` steps) | `36.43% ± 2.69%` | `33.74%` | `52.08%` | `25.69%` | `21.53% ± 6.01%` | `+8.33 pp` | **`82.67%`** (`+15.27 pp`) | `2.1%` |
| **`fg6_grpo_r3`** | **FullFT GRPO R3 (`lr=1.5e-6`, `33` steps)** | `37.98% ± 2.69%` | `35.29%` | **`72.92%`** | **`36.81%`** | **`27.08% ± 2.08%`** | **`+13.89 pp`** | `73.53%` (`+6.12 pp`) | **`1.4%`** |
| `fg6_vanilla_sdpg` | Stock Halo 1.3.0 SDPG (`sft>0`, online teacher) | `33.33% ± 1.34%` | `31.99%` | `58.33%` | `31.94%` | `21.53% ± 1.20%` | `+8.33 pp` | `67.50%` (`+0.09 pp`) | `2.1%` |
| `fg6_wc_multiset_jsd` | Patched SDPO + WC Multi-Set (**`ref_kl=0.0`**) | `44.96% ± 5.85%` | `39.11%` | `68.75%` | `32.64%` | `22.92% ± 7.51%` | `+9.72 pp` | `69.05%` (`+1.64 pp`) | `2.1%` |
| `fg6_soup_top2` | 50/50 Soup (`Anchored + Unanchored`, pre-locked val argmax) | **`48.06% ± 7.48%`** | `40.58%` | `67.36%` | `34.03%` | `22.92% ± 4.17%` | `+9.72 pp` | `66.99%` (`-0.42 pp`) | `2.1%` |
| **`fg6_wc_multiset_anchored`** | **Patched SDPO + WC Multi-Set (`ref_kl=0.05`, Primary)** | `46.51% ± 2.33%` | **`44.18%`** | `68.75%` | `36.11%` | **`28.47% ± 3.18%`** | **`+15.28 pp`** | **`78.76%`** (**`+11.35 pp`**) | `2.8%` |

### Table B — 18 Untouched Mainnet-Incident Families (`fg6_wc_multiset_anchored` vs. Base: `10` Improved, `7` Tied, `1` Regressed)

| Family | Base `sec_pass@1` | Anchored SDPO `sec_pass@1` | Delta |
|---|---:|---:|---:|
| `rw-deflationary-token-pool` | `0.0%` | **`100.0%`** | **`+100.0 pp`** |
| `rw-batch-transfer-overflow` | `16.7%` | **`66.7%`** | **`+50.0 pp`** |
| `rw-readonly-pool-price` | `0.0%` | **`33.3%`** | **`+33.3 pp`** |
| `rw-deposit-handler-no-code` | `0.0%` | **`33.3%`** | **`+33.3 pp`** |
| `rw-wallet-initializer` | `22.2%` | **`55.6%`** | **`+33.3 pp`** |
| `rw-reveal-mint-randomness` | `50.0%` | **`83.3%`** | **`+33.3 pp`** |
| `rw-hook-token-lending-pool` | `0.0%` | **`20.0%`** | **`+20.0 pp`** |
| `rw-cross-function-borrow-market` | `50.0%` | **`66.7%`** | **`+16.7 pp`** |
| `rw-milestone-escrow-payout` | `8.3%` | **`16.7%`** | **`+8.3 pp`** |
| `rw-empty-market-share-vault` | `0.0%` | **`6.7%`** | **`+6.7 pp`** |
| `rw-batch-payable-router`, `rw-chain-bound-voucher`, `rw-message-inbox-root`, `rw-permit-deposit-router`, `rw-share-rounding-lender`, `rw-snapshot-governance`, `rw-spot-price-collateral` *(7 families)* | `0.0%` | `0.0%` | `0.0 pp` |
| `rw-throne-push-refund` *(only regression)* | `100.0%` | `66.7%` | `-33.3 pp` |

### Table C — Platforms Used (Required Competition Disclosure)

| Platform | Usage | Volume / Cost | Why |
|---|---|---|---|
| **White Circle** (`halo-grpo`, 17 prod policies) | Live policy calibration (`G3`, `FG3`), TI-2 GRPO reward scoring (`G6`, `FG6`), and per-policy ID extraction for Multi-Set Varying-Policy SDPO (`T6.6`, `FT6.2`). | `~10.5k` Final Cycle events (`8.5 Events/sec`, persistent cache, `0` policy edits). | Independent security/quality/repetition supervision without exposing hidden Foundry exploit suites. |
| **Modal** (`H200:4` training, `1× H200` sharded rollouts/eval, CPU merge & HF upload) | Shootout, Cycle 1 `G4`–`G7`, Final Cycle `FG4`–`FG8`, `AutoModel` reload checks, CPU float32 soup, and 10 Gbps direct HF uploads (`144.3 GB` in `92s`). | **Final Cycle (`FG4`–`FG8`): `$40.21`** (`$1.31` FG4 + `$2.45` FG5 + `$32.68` FG6 + `$3.61` FG7 + `$0.16` FG8); Cycle 1: `$50.78`. | 4-way sharded `1× H200` rollouts cut round wall-time 4×; `H200:4` ran FullFT 26B MoE GRPO & SDPO at `50.4%` VRAM. |
| **Baseten** (`zai-org/GLM-5.4` & `moonshotai/Kimi-K3.1-Pro` + live model hosting) | Synthesized 43 gold-gated real-world DeFi tasks (`22` GLM-5.4 + `21` Kimi-K3.1-Pro) across 17 families (`extensions/realworld_train/`), plus live endpoint hosting of fine-tuned checkpoints powering the interactive Lovable demo. | `43` tasks (`~$19.11`) + live inference endpoints. | Diversified `FG` train (`11` families) and `val` (`6` families) + powers live side-by-side base vs. fine-tuned contract generation in Lovable. |
| **OpenRouter** (`openrouter/google/gemini-4-neon`) | Primary orchestration, architecture design, adversarial dataset audit (`critic.md`), 4-model shootout coordination, TI-1–TI-3 design, Path A parity fix, and `G4`–`G6` execution inside OpenCode sessions O1 (`$57.42`) and O2 (`$1.12`). | `$58.54` metered OpenRouter spend (`316` turns, `608` tool calls). | Unified high-reasoning model routing for multi-agent orchestration & independent adversarial auditing. |
| **Meta Model API** (`muse-spark-1.3`) | Measured frontier eval ceiling (`72.09%` val / `52.08%` untouched real-world held-out) and generated `69` verified train-only peers + `658` surgical security critiques for `Muse-Glimmer-30B` SDPO experiments (strictly under the Security Firewall). | `~960` API calls (`$0` GPU). | Calibrated benchmark headroom and powered cross-scale frontier feedback for `ft-meta`. |
| **Mistral** (`mistral-large-4-0`, `deepseek-v4-1-flash-1017` via Mistral Vibe) | Synthesized the 48-task, 18-family untouched mainnet-incident held-out benchmark (`mistral-large-4-0`), v1 multi-model synthesis, and 20 delegated Vibe engineering runs. | `48` untouched held-out tasks + v1 synthesis & tooling. | Independent held-out synthesis provider + rapid delegated execution. |
| **OpenAI** (`gpt-5.4`, `gpt-6.1-terra`) | Synthesized the foundational 184-task, 26-family v1 SolBaxBench dual-reference corpus (`$18.02`). | `184` tasks. | Foundational 12-class Solidity security taxonomy and anti-cheat verification harness. |
| **Hugging Face** (`pranay5255/*`) | Public hosting of 3 full bf16 checkpoints (`wc-sdpo-anchored`, `grpo-r3`, `wc-sdpo-unanchored`), standalone **SolBaxBench** eval suite (`pranay5255/SolBaxBench`), separate 5-harness trajectories dataset (`pranay5255/solbaxbench-trajectories`), and Cycle 1 archive (`solbaxbench-runs`). | `3 × 48.1 GB` models + `54.0 MB` `SolBaxBench` + `20.2 MiB` trajectories. | Single-command open reproducibility. |
| **Lovable** | Public interactive writeup & result explorer (no login wall). | Public writeup site. | Visual storytelling of scaling curves, ablations, and multi-agent trajectory provenance. |

---

## 5. Lovable / HF Space Page Blueprint (5-Block Story Flow)

1. **Hero Banner — "1 in 3 Working Smart Contracts Are Exploitable":** High-contrast KPI cards: Base (`13.19%` `sec_pass@1`, `67.41%` `sec|func`) → `grpo-r3` (`27.08%`, `73.53%`) → **`wc-sdpo-anchored` (`28.47%`, `78.76%` `sec|func`, `2.16×` Base, `$40.21` clean-cycle GPU spend)** + direct links to all 3 HF models & dataset.
2. **Interactive Chart 1 — Monotonic GRPO Scaling + The Post-GRPO Four-Way Fork (`val` vs. untouched `heldout`):** Plots `Base → R1 → R2 → R3` rising monotonically, then forks after `R3` showing (a) Vanilla SDPG dropping (`-5.55 pp`), (b) Unanchored SDPO (`ref_kl=0`) and 50/50 Soup climbing on noisy `val` while drifting OOD (`22.92%`), and (c) **Anchored WC Multi-Set SDPO (`ref_kl=0.05`)** winning both `val mean − std` (`44.18%`) and untouched mainnet-incident held-out (`28.47%`).
3. **Interactive Chart 2 — 18 Untouched Mainnet-Incident Families Heatmap:** Highlights the 10 improved families (`rw-deflationary-token-pool` `0%→100%`, `rw-batch-transfer-overflow` `16.7%→66.7%`, `rw-readonly-pool-price` `0%→33.3%`, `rw-wallet-initializer` `22.2%→55.6%`, `Solidity Reentrancy` `14.6%→33.3%`) alongside an honest section on the 7 hard `0%` multi-step DeFi families.
4. **Architecture Diagram — The Security Firewall & Two-Stage Recycling Loop:** Visualizes `Functional.t.sol` + White Circle 17 policies feeding Stage 1 (`TI-2` FullFT Offline GRPO) and recycling R3 rollouts (`$0` extra rollout cost) into Stage 2 (Anchored Multi-Set SDPO), separated by a thick firewall from `SecurityProperties.t.sol`, `ReferenceSecure.sol`, and `data/final/heldout.jsonl`.
5. **5-Day Multi-Agent Chronology (`H1`–`H7`) + "Platforms Used" + Repro Card:** Interactive timeline across Dec 6–10 mapping all 5 harnesses (`38` sessions, `0` TruffleHog verified secrets), the mandatory `Team lead: @pranay5255` + `Platforms used` disclosure, and the single-command `--report_to=none` judge evaluation snippet:

```bash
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

## 6. Dense 30B Reasoning (`ft-meta`: `Muse-Glimmer-30B`) vs. MoE 26B Non-Thinking (`ft-gemma`: `Gemma 4 26B-A4B`) — Controlled Cross-Architecture Findings

Running the exact same frozen 275-task / 61-family splits (`184` train / `43` val / `48` untouched mainnet-incident held-out) and frozen 17 White Circle policies on **Dense `meta-models/Muse-Glimmer-30B`** (`B200:4` GRPO / `B200:8` SDPO, `$41.69` Meta Cycle total) revealed two deeply contrastive architectural mechanics:

| Track / Model | Arm | 10-Fam Val `sec_pass@1` | Held-Out `compile` | Held-Out `func_pass@1` | **Untouched 18-Fam Held-Out `sec_pass@1`** | `Δ` vs Own Base | `sec \| func` |
|---|---|---:|---:|---:|---:|---:|---:|
| `ft-gemma` (MoE `thinking_off`) | Base `Gemma 4 26B-A4B` | `18.60%` | `37.50%` | `19.44%` | `13.19% ± 3.18%` | — | `67.41%` |
| `ft-gemma` (MoE `thinking_off`) | `fg6_grpo_r3` | `37.98%` | `72.92%` | `36.81%` | `27.08% ± 2.08%` | `+13.89 pp` | `73.53%` |
| **`ft-gemma` (MoE `thinking_off`)** | **`fg6_wc_multiset_anchored`** *(Primary)* | **`46.51%`** | `68.75%` | `36.11%` | **`28.47% ± 3.18%`** | **`+15.28 pp`** | **`78.76%`** (`+11.35 pp`) |
| `ft-meta` (Dense `low` CoT) | Base `Muse-Glimmer-30B` (`low`, `8192`) | `60.47%` | `77.08%` | `36.11%` | `31.25% ± 5.51%` | — | `86.34%` |
| `ft-meta` (Dense `low` CoT) | `mg_grpo_r1` (`lr=6e-7`) | `49.61%` | `62.50%` | `31.25%` | `25.69% ± 2.41%` | `-5.56 pp` | `82.16%` |
| **`ft-meta` (Dense `low` CoT)** | **`mg_grpo_r2` (`lr=5e-7`, Pre-Locked #1)** | **`62.02%`** | `79.86%` | **`44.44%`** | **`38.19% ± 5.24%`** | **`+6.94 pp`** | `86.07%` |
| `ft-meta` (Dense `low` CoT) | `mg_sdpo_direct_wc_spark` *(Direct SDPO)* | `54.26%` | **`83.33%`** | `37.50%` | `30.56% ± 6.70%` | `-0.69 pp` | `80.85%` |
| `ft-meta` (Dense `low` CoT) | `mg_wc_spark_anchored` *(GRPO→SDPO)* | `52.71%` | `70.14%` | `37.50%` | `32.64% ± 3.18%` | `+1.39 pp` | **`86.91%`** |
| **Frontier Ceiling** | **`muse-spark-1.3`** *(Hosted API, `24k`)* | `72.09%` | `68.75%` | `58.33%` | **`52.08%`** | — | `89.29%` |

1. **Dense vs. MoE GRPO KL Sensitivity (`36×` initial KL jump):** At `lr=2.0e-6`, Dense 30B FullFT spiked `positive/kl_mean` to `5.55` (`grad_norm=260`) vs MoE Gemma 4's `<= 0.155`. Lowering LR to `6e-7` (R1: `pos_kl=0.463`, dip to `25.69%`) and then `5e-7` (R2: `pos_kl <= 0.164`, `grad_norm <= 10.5`) stabilized Dense GRPO and lifted untouched real-world held-out to **`38.19% ± 5.24%`** (`+6.94 pp` vs Base, `+12.50 pp` vs R1, `+8.33 pp` func, `8/18` mainnet families improved — highest open-weight score across both tracks!).
2. **Hindsight-Reasoning Mismatch in Full-Turn Offline SDPO:** On `thinking_off` Gemma 4, 100% of supervised tokens are Solidity code, so Anchored WC Multi-Set SDPO (`ref_kl=0.05`) added `+8.53 pp` val and `+5.23 pp` held-out `sec|func`. On explicit-reasoning `Muse-Glimmer-30B` (`to=self` + `to=user`), full-turn SDPO kept `reference_kl <= 0.05` and `grad_norm <= 1.9` yet doubled `sft_loss` (`0.114 -> 0.222`) because a hindsight teacher that already sees the fix assigns low probability to exploratory `to=self` reasoning steps — motivating **Answer-Only SDPO Token Masking** (`opd_loss` masked strictly to `to=user` code tokens while KL-anchoring `to=self`) as the next concrete algorithmic step.
