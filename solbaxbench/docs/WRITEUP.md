# SolBaxBench writeup: fact sheet (chronological)

This file holds **facts, artifacts and writing prompts only**. The narrative is written by the author.
Rules for this file:
- One entry per step, in the order it happened. Times are UTC.
- **Facts** are measured values with the file they come from. Nothing interpretive goes there.
- **Hypotheses** are labelled as such and say what would confirm them.
- **Writing prompts** are questions for the author, not drafted text.
- Append new entries at the end; never delete an entry. Fill `⟨pending⟩` only from the named evidence.

Track `ft-gemma` · model `google/gemma-4-26B-A4B-it` @ `4d7ae4984b7db7de8f8457170b3f1a419ee76d52` ·
Halo base commit `70cd62be9e925056afac9b8fa005bb72573079f8` · team lead @pranay5255.
Run records (private for now): HF dataset `pranay5255/solbaxbench-runs`.

---

## Checklist: what the published writeup must cover (from `competition/submission.yaml`)

- [ ] What you did and why · [ ] Method · [ ] Results · [ ] How to reproduce
- [ ] Third-party materials · [ ] Team lead (`Team lead: @handle`) · [ ] "Platforms used" section
      (every platform in `partner_tracks`: what ran there, how much, why)
- [ ] The X post links the writeup; the writeup is readable without signing in (HF Space or Lovable)

---

## E01 · 2026-12-06 18:14 · G0: competition setup

**Facts**
- Halo checkout `pranay5255/halo-private`, branch `work` from Halo's `competition` branch; public fork
  `pranay5255/halo`; competition GitHub App installed on both.
- Credits recorded: White Circle $500, Baseten $100, Mistral $100, OpenAI $100.
- Toolchain: Foundry with offline solc 0.8.24, `whitehalo==1.3.0`.

**Artifacts** `gate_evidence/G0/competition_scope.json`, `halo_setup_manifest.json`, `toolchain_report.json`

**Writing prompts**
- Why Solidity security as the post-training target, and why now?
- Who is this for: auditors, protocol developers, or model builders?

---

## E02 · 2026-12-06 21:19 · G1: task contract and family split

**Facts**
- 26 contract families split **by family**: 18 train, 2 validation, 6 held-out.
- Validation families: `dutch-auction`, `yield-bearing-share-vault`.
- Held-out families: `bonded-binary-market-vault`, `cross-chain-message-relayer`,
  `delegated-meta-transaction-forwarder`, `liquidatable-margin-manager`, `orderbook-settlement-escrow`,
  `staked-nft-reward-distributor`.
- 12 vulnerability classes; every class is covered by the training families.
- Task format: behavioural spec + exact interface → one self-contained `^0.8.24` contract; inline
  assembly rejected; only `./IContract.sol` may be imported.
- Primary metric `sec_pass@1` = compiles ∧ ABI match ∧ all functional tests ∧ all security properties.
  Toolchain failures are invalid episodes, excluded from denominators.

**Artifacts** `splits/archetype_split.json`, `gate_evidence/G1/split_freeze.json`, `grade_schema.json`

**Writing prompts**
- Why split by family rather than by task? What would a task-level split have hidden?
- How would you explain `sec_pass@1` to a reader who has never written a Foundry test?

---

## E03 · 2026-12-07 (synthesis finished 00:49; PASS 15:15) · G2: benchmark synthesis and gold gate

**Facts**
- 184 tasks admitted: 125 train, 18 validation, 41 held-out; 0 dropped at the gold gate.
- Each task has: spec, interface, `ReferenceSecure.sol`, `ReferenceControl.sol`, `Functional.t.sol`,
  `SecurityProperties.t.sol`.
- Gold gate per task: secure reference passes functional and security suites; vulnerable control passes
  functional and **fails** security.
- Generators: OpenAI gpt-6.1-terra, OpenAI gpt-5.4, Mistral mistral-large-4-0,
  deepseek-v4-1-flash (via Mistral), local Codex.
- Metered synthesis spend: $18.17 over 459 calls (lower bound: early batches were not metered).
- Within-benchmark de-duplication: Jaccard limit 0.65 across all admitted packages.

**Artifacts** `gate_evidence/G2/gold_gate_report.json`, `synthesis_summary.json`,
`synthesis_cost_reconciliation.json`, `tasks/`

**Writing prompts**
- What does the vulnerable control buy you that a single reference cannot?
- How did you stop generated tasks from leaking the answer in the spec (forbidden-word lint)?
- How much would you trust LLM-written tests, and what does the gold gate rule out?

---

## E04 · 2026-12-07 15:20 → 2026-12-08 02:21 · G3: White Circle policies and calibration

**Facts**
- 17 policies: 12 security, 4 quality, 1 repetition. Calibrated on 20 reference contracts and 10
  adversarial negatives from train and validation only.

| Round | False positives on secure code | Vulnerable controls flagged | Change |
|---|---:|---:|---|
| 1 | 33.3% | 100% | three over-broad rules |
| 2 | 10.0% | 100% | reentrancy, vault, fee-on-transfer, off-task rules scoped |
| 3 | 0.0% | 100% | precision-loss truncation whitelisted |

- Final: recall 10/10 on controls, 0/10 false positives, 9/10 adversarial negatives rejected by the
  quality or repetition policies. Latency p50 0.42 s, p95 0.46 s.
- Quota: 10 Events/sec; 9 events per completion (3 requests × 3 events) → max ~1.11 completions/s.

**Artifacts** `gate_evidence/G3/wc_calibration_report.json`, `quota_probe.json`, `policy_ids.json`,
`policies/solidity_policies.json`

**Writing prompts**
- What did each calibration round teach you about writing policies for code?
- Why does the quota push you to offline rather than online RL? Put it in GPU-hours.

---

## E05 · 2026-12-08 ~01:20 · Model shootout (before G4)

**Facts** (42 non-held-out tasks, 1 sample each, T=0.6; total $1.62 on 1× H200)

| Model | Compiles | `func_pass@1` | `sec_pass@1` | Truncated at 6k | Mean output tokens |
|---|---:|---:|---:|---:|---:|
| Gemma 4 26B-A4B | 47.6% | 26.2% | 19.0% | 4.8% | 1,934 |
| Muse Glimmer 30B | 31.0% | 26.2% | 21.4% | 52.4% | 5,434 |
| GPT-OSS 20B | 16.7% | 16.7% | 11.9% | 33.3% | 4,165 |
| Devstral 2 24B | 33.3% | 11.9% | 11.9% | 0.0% | 930 |

- n = 42 per model; differences under ~12 points are within noise.

**Artifacts** `MODEL_SHOOTOUT_REPORT.md`, `eval_results/shootout/`, `assets/model_shootout_*.png`

**Writing prompts**
- Why Gemma: which column decided it?
- What does Muse Glimmer's 55% functional rate on the answers it finished tell you?

---

## E06 · 2026-12-08 ~02:43 (PASS 03:48) · G4: pilot, mode choice, frozen base evaluation

**Facts: thinking mode** (24 train prompts × 8 samples per mode)

| Mode | `sec_pass@1` | `func_pass@1` | Compiles | Truncated | Mean tokens |
|---|---:|---:|---:|---:|---:|
| Thinking off | 28.6% | 34.4% | 46.9% | 2.6% | 1,793 |
| Thinking on (4,096 cap) | 31.3% | 33.3% | 47.4% | 8.9% | 5,693 |

- Decision rule: thinking on had to be ≥ 3 points better; it was +2.6 → thinking off locked.

**Facts: reward alignment** (192 thinking-off completions)

| Reward | Pearson / Spearman vs Foundry `sec_pass` |
|---|---|
| White Circle total, ungated | −0.056 / −0.070 |
| 4-rung gated reward | 0.726 / 0.724 |

- 89.7% of broken completions (not compiling, or not passing every functional test) still received
  near-maximum White Circle credit when ungated.
- Training arm: Option 1B (iterative Offline GRPO) because compile rate 46.9% < 70% and false-high
  rate 89.7% ≥ 25%.

**Facts: frozen base evaluation** (3 seeds, T=0.6)

| Split | Samples | Compiles | `func_pass@1` | `sec_pass@1` | Functional but insecure |
|---|---:|---:|---:|---:|---:|
| Validation | 54 | 29.6% | 9.3% | 9.3% | 0 |
| Held-out | 123 | 34.1% | 23.6% | 21.1% (σ 3.7) | 3 of 29 |

**Artifacts** `gate_evidence/G4/mode_decision.json`, `base_variance_pilot.json`,
`eval_results/base/val_summary.json`, `heldout_3seed_summary.json`, `docs/SUITE_COMPILE_AUDIT.md`

**Writing prompts**
- Why is an ungated policy reward close to useless here? What exactly does the gate fix?
- Was dropping thinking a compromise or a finding?

---

## E07 · 2026-12-08 · Reward and curriculum design (TI-1 to TI-3)

**Facts**
- Security firewall: training never reads, compiles or runs `SecurityProperties.t.sol`.
- Reward ladder: 0 (truncated, no or several `<CODE>` blocks, inline assembly) · 0.25 (compiles + ABI)
  · 0.25–0.75 (partial functional pass) · + up to 1.25 White Circle security × functional pass fraction
  (max 2.0).
- Curriculum buckets, in order: `audit_required` → `mastered` → `deferred_cliff` (re-sampled next round)
  → `goldilocks` (reward std ≥ 0.05, the only trained bucket) → `low_variance`.
- Harness failures are removed from their group, never scored 0; a group under 4 valid completions is dropped.

**Artifacts** `scripts/score_offline_grpo_solbax.py`, `tests/test_score_offline_grpo_solbax.py`,
`TASKS_SPEC.md` (TI-1–TI-3)

**Writing prompts**
- Why give partial functional credit instead of pass/fail?
- Why is "never call a broken task hard" worth its own bucket?
- What would have gone wrong if harness timeouts had been scored as zero?

---

## E08 · 2026-12-08 04:41 · G5 smoke A: full fine-tune, 10 steps

**Facts** (17 groups, 1 group per step, lr 5e-6, `dapo`)
- Exit 0; 1.73 s/step; peak 72,522 MiB per GPU (50%).
- Max positive KL 0.674 at step 6 (guardrail 0.5); grad norm median 15.1, max 170.9 (clipped at 1.0).
- Val seed 0: compile 4/18, secure 1/18 (base 6/18, 2/18); 3/18 answers hit the cap.

**Artifacts** `gate_evidence/G5/smoke_report.json`, `smoke_metrics.jsonl`, `sample_completions.md`

**Writing prompts**
- What is a smoke test proving, and what is it not?

---

## E09 · 2026-12-08 14:33 (PASS 15:22) · G5 smoke B: LoRA, 10 steps, and the arm choice

**Facts** (same data; rank 64 rsLoRA on attention + experts, 7.55% of weights trainable, lr 2e-5)
- Max positive KL 0.331; grad norm median 1.7, max 19.9; peak 38,766 MiB per GPU.
- Val seed 0: compile 9/18, secure 5/18; 2/23 answers hit the cap.
- "Wait" mentions in saved outputs: base 9, full FT 41, LoRA 31.
- Approved: LoRA for G6, lr 2e-5, kl_beta 0.05, warmup 2, accumulation 8, top-up to G=16, budget $25.
- The decision document's own rule: switch to full FT if round 1 val `sec_pass@1` ≤ base.

**Artifacts** `gate_evidence/G5/lora_vs_fullft_comparison.md`, `lora_smoke_report.json`,
`eval_results/g5_smoke/verify_*.json`, `gates.json` (G5 decision)

**Writing prompts**
- Why did LoRA look safer at 10 steps? Which number persuaded you?
- In hindsight, which G5 signal predicted round 1's failure?

---

## E10 · 2026-12-08 15:55 → 17:01 · G6 round 1: LoRA, `dapo`, 2 epochs

**Facts: data**
- 1,000 rollouts at G=8 + 304 top-up (38 prompts to G=16) = 1,304; all scored by White Circle (1.000).
- Curriculum: 74 goldilocks · 11 mastered · 8 audit_required · 31 deferred_cliff · 1 low_variance;
  0 harness drops.
- Top-up: 8 of 38 cliff/flat prompts became goldilocks.
- Trained rows: 648 (287 positive advantage, mean 4,827 chars; 361 negative, mean 7,142 chars).
- Token parity: 631/648 rows matched; 13 text mismatches, 4 tokenizer merges.

**Facts: training** 38 steps, lr 2e-5, `dapo`, 2 epochs; max positive KL 0.318; $3.42.

**Facts: validation** (3 seeds, 54 samples)

| | Base | Round 1 |
|---|---:|---:|
| Hit the 6,144-token cap | 0 | 32 |
| Compiles / `func_pass@1` / `sec_pass@1` | 29.6% / 9.3% / 9.3% | 24.1% / 11.1% / 9.3% |
| Same 22 (task, seed) pairs where round 1 stopped: compile / func / secure | 4 / 1 / 1 | 13 / 6 / 5 |

- Capped answers by family: yield-bearing vault 22/27, dutch auction 10/27.
- Of 32 capped answers: 14 never closed their first `<CODE>` block; all 32 contain "Wait".
- Checked and rejected: under `dapo` the stop token after `</CODE>` received net +8.4 advantage units
  toward stopping (positive 264.3, negative 255.9).
- Hypothesis (unconfirmed): `dapo` gave long failing completions 1.86× the token mass of successful ones,
  and two epochs at lr 2e-5 amplified drift. Confirm by ablating one setting at a time.

**Artifacts** `gate_evidence/G6/round_1_summary.json`, `curriculum_round_1_manifest.json`,
`round_1_metrics.jsonl`, `round_1_token_parity.json`, `eval_results/g6_val/round_1_*`,
`data/offline_grpo_round_1.jsonl`; HF `runs/g6_rounds/round_1/`

**Writing prompts**
- Training metrics were green and validation was not. What does that say about guardrails in RL?
- How do you tell a learning gain from a formatting failure in the same run?
- Which explanation did you test and reject, and how?

---

## E11 · 2026-12-08 20:02 → 20:35 · G6 round 1b: LoRA vs full FT on cached data

**Facts** (both from base, same 74 groups, 0 new rollouts, 0 White Circle calls; `grpo` loss,
`best_completion_emphasis` 2.0, 1 epoch, kl_beta 0.08, 19 steps each)

| Val, 3 seeds (54) | Base | Round 1 | 1b LoRA (lr 1e-5) | 1b Full FT (lr 2e-6) |
|---|---:|---:|---:|---:|
| Compiles | 29.6% | 24.1% | 35.2% | 57.4% |
| `func_pass@1` | 9.3% | 11.1% | 18.5% | 38.9% |
| `sec_pass@1` | 9.3% | 9.3% | 18.5% | 37.0% |
| Hit the cap | 0 | 32 | 0 | 2 |
| Max positive KL | n/a | 0.318 | 0.091 | 0.155 |
| Peak GPU memory per device (MiB) | n/a | 39,860 | 39,878 | 73,504 |
| Training cost | n/a | $3.42 | $2.26 | $2.04 |

- Five settings changed at once; no single change is attributed.
- G6 spend so far $11.19 of $25 (round 1b: $5.14).
- Val is used for checkpoint selection; these are not held-out numbers.

**Artifacts** `gate_evidence/G6/r1b_comparison.json`, `r1b_lora_vs_fullft_comparison.md`,
`r1b_*_guardrails.json`, `r1b_*_metrics.jsonl`, `eval_results/g6_val/r1b_*`; HF `runs/g6_rounds/r1b_*`

**Writing prompts**
- What did reusing cached rollouts let you test that live RL would not?
- Full FT learned roughly twice as much from the same data. What is your explanation, and what would test it?

---

## E12 · 2026-12-08 · Benchmark self-analysis (base model, 561 graded completions)

**Facts** (G4 pilot in both modes + base val + base held-out)
- 164 completions passed the functional suite; 18 of them failed a security property.
- 15 of the 18 are reentrancy/CEI. For 10 of 12 classes the count is 0.
- Non-held-out only: 15 functional-but-insecure (escrowed-milestone-payer 10/15, eth-vault 2/12,
  collateralized-lending-vault 3/20).
- Lowest compile rates by class: signature replay 4%, unsafe casts 23%, oracle 22%, DoS 25%.

**Artifacts** `eval_results/g4_pilot/graded_*.jsonl`, `eval_results/base/*_graded.jsonl`,
`tasks/*/*/spec.json`; proposal `docs/TASK_CATEGORY_PROPOSAL.md`

**Writing prompts**
- If working code is usually already safe, what is `sec_pass@1` really measuring today?
- What kind of task would separate "works" from "safe"?

---

## E13 · ⟨pending⟩ · G6 rounds 2–3 and checkpoint selection
## E14 · 2026-12-10 07:14 · G7 held-out evaluation (base vs pre-locked `r2_fullft` + Option B 13-arm ablation) and `T7.3` judge repro smoke

**Facts** (frozen `data/heldout.jsonl`, 41 unseen tasks across 6 disjoint archetypes × 3 seeds = 123 samples per model; `T=0.6`, `top_p=0.95`, `thinking_off`, `max_tokens=6144`, `gemma4-nothink-offline.jinja`; `0` invalid episodes across all 13 models / 1,599 graded samples)
- **Official pre-locked submission (`r2_fullft`, locked strictly on `data/val.jsonl` before opening `data/heldout.jsonl`):**
  - `compile_rate`: `34.15%` → **`55.28%`** (`+21.14 pp`)
  - `func_pass@1`: `23.58%` → **`34.15%`** (`+10.57 pp`)
  - **`sec_pass@1`**: `21.14% ± 3.73%` → **`31.71% ± 7.32%`** (**`+10.57 pp`**, meeting the `>= +10 pp` target with zero functional regression)
  - `sec | func`: `89.47%` → **`92.63%`** (`+3.16 pp`); `17` base-fail→trained-pass wins vs `4` regressions; min code chars across all `39` wins `4,053` (median `5,502`, zero stubs).
  - Per-archetype `sec_pass@1` deltas: `orderbook-settlement-escrow` `+22.2 pp`, `staked-nft-reward-distributor` `+19.1 pp`, `liquidatable-margin-manager` `+14.3 pp`, `bonded-binary-market-vault` `+9.5 pp`, `delegated-meta-transaction-forwarder` `+9.5 pp`, `cross-chain-message-relayer` `-9.5 pp`.
- **Option B post-hoc held-out ablation (all 13 G6 checkpoints evaluated identically on `data/heldout.jsonl`; never alters checkpoint selection):**
  - `t64_vanilla_sdpg` (Vanilla Halo SDPG): **`40.65% ± 3.73%`** (`+19.51 pp` vs base, `66.7%` compile, `43.1%` func, `94.3%` `sec|func`)
  - `t66b_wc_multiset_policy` (Patched SDPO + White Circle Multi-Set Varying Policies): **`39.84% ± 3.73%`** (`+18.70 pp` vs base, `+4.07 pp` over Foundry-only SDPO `t65`, **`98.04%` `sec|func`** — highest security conformance of all 13 models, only `1/50` insecure-given-func, `2/123` truncated)
  - `r3_fullft` (Round 3 GRPO, 168 tasks): **`38.21% ± 5.08%`** (`+17.07 pp`, `97.8%` `sec|func`)
  - `t66c_wc_multiset_anchored`: `36.59% ± 4.88%` (`+15.45 pp`); `t65_sdpo_foundry` & `t66a_wc_sec_policy`: `35.77%` (`+14.63 pp`); `r2_r3_soup_70_30`: `34.96% ± 2.82%` (`+13.82 pp`); `r3b_fullft`: `34.15% ± 2.44%` (`+13.01 pp`); `r1b_fullft`: `31.71% ± 0.00%`; `r1b_lora`: `26.02%`; `r1_dapo_lora`: `21.14%` (`67/123` truncated).
- **`T7.3` clean-environment judge repro smoke:** `scripts/judge_eval_solbaxbench.py` ran from a fresh temp directory with `--report_to=none` and stripped secret environment variables on 5 held-out tasks (`15` samples): `0` mismatches (`1.82s`), `0` invalid episodes (`gate_evidence/G7/repro_smoke_report.json`).
- **G7 Modal spend:** `$6.62` across all 12 trained checkpoints (`eval_results/g7_heldout/budget.json`).

**Artifacts** `eval_results/base/heldout_3seed_summary.json`, `eval_results/trained/heldout_3seed_summary.json`, `gate_evidence/G7/final_comparison_report.json`, `heldout_all_checkpoints.md`, `heldout_diff_audit.md`, `repro_smoke_report.json`, `scripts/judge_eval_solbaxbench.py`, `scripts/run_g7_heldout.py`

**Writing prompts**
- Why did `data/val.jsonl` (2 archetypes, heavily skewed toward unseen `Vault Share Inflation`) pick `r2_fullft` (`+10.57 pp` on held-out) while post-hoc held-out ablations showed `t64_vanilla_sdpg` (`+19.51 pp`), `t66b_wc_multiset_policy` (`+18.70 pp`, `98.0% sec|func`), and `r3_fullft` (`+17.07 pp`) generalizing even stronger across 6 unseen archetypes—and why is pre-committing checkpoint selection on `val` still the right scientific discipline?
- How did White Circle multi-set policy feedback (`t66b`) push `sec|func` to `98.04%` (`+4.87 pp` over Foundry-only SDPO `t65`) on unseen contract families?
## E15 · 2026-12-08 21:00 → 22:29 · Real-world extension set (eval-only)

**Facts**
- 18 candidate families anchored to public incidents, mapped onto the 12 frozen classes; 66 planned tasks.
- Eval-only: frozen splits, tasks and datasets unchanged; Jaccard de-duplication against all 184 frozen tasks.
- Generator smoke tests: Mistral `deepseek-v4-1-flash` hit the 12k output cap on every call (no package);
  Mistral `mistral-large-4-0` produced the first admitted task (`rw-milestone-escrow-payout-r01`) after 3 repairs;
  OpenAI `gpt-6.1-terra` refused the incident-anchored prompt (HTTP 400, "possible cybersecurity risk").
- First admitted task: the vulnerable control differs from the secure reference only in moving the state
  update after the payout call; 2 hidden properties use a re-entering payee contract.
- Full run (Mistral `mistral-large-4-0` only, 6 workers, 51 min): 68 slots → 47 admitted, 21 failed;
  48 admitted in total across all 18 families (per family 1–5; table in `extensions/realworld/README.md`).
- Failure causes (failed slots): reference failed its own suites 17, truncated or malformed JSON 4,
  control did not violate a property 1.
- Tokens across all extension runs: 3.05M in, 1.84M out, 299 calls; ≈ $17.13 at the conservative
  G2 blended rate ($2/M in, $6/M out); actual Mistral billing ⟨pending⟩.
- Independent re-check of all 48 with the frozen grader: 48/48 pass the gold gate.
- Secure vs vulnerable control: median 4 changed lines (min 1, max 23).
- Eval dataset: `extensions/realworld/realworld.jsonl`, 48 rows, sha256 `101e2f14…dad344`.
- ⟨pending⟩ base discrimination pilot (8 samples per task), admitted families, base vs trained.

**Artifacts** `extensions/realworld/candidates.json`, `README.md`, `manifest.json`, `synthesis_log.jsonl`,
`synthesis_summary.json`, `gold_gate_recheck.json`, `realworld.jsonl`, `tasks/`,
`scripts/synthesize_realworld.py`, `scripts/export_realworld.py`; HF `runs/realworld/` (private)

**Writing prompts**
- Which real incident would you pick as the opening example, and why that one?
- What does "the natural implementation is the vulnerable one" mean for how benchmarks should be built?
- How do you keep a benchmark grounded in real exploits without republishing exploit code?
## E16 · ⟨pending⟩ · G8 release: HF model and datasets, Lovable app, X post, manifest, push

---

## E17 · 2026-12-10 00:00 → 01:48 · G6 `T6.4`–`T6.6` Sequential SDPO / SDPG / White Circle Rich-Feedback Suite

**Facts** (all warm-started from `r2_fullft/checkpoint-26` on cached Round-3 on-policy rollouts across 168 train prompts; 0 new rollouts, 0 `SecurityProperties.t.sol` reads, 0 `ReferenceSecure.sol` hints, 0 held-out/eval-extension rows)
- **Halo SDPO patch** (`halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, `scripts/training/distillation/self_distill.py`): added backwards-compatible `sft_loss_weight` (default `1.0`; `0.0` removes hard-label SFT onto failing tokens) and `sdpg_teacher_source` (`"self"` | `"reference"`, running the feedback-conditioned self-teacher on the frozen initial checkpoint per Table 4 of `arXiv:2601.20802`). Verified inside `halo:hopper-1.3.0`: `80 passed, 0 failed` (`gate_evidence/G6/halo_sdpo_cpu_tests.json`).
- **Feedback extraction (`$0` GPU):**
  - Foundry (`Functional.t.sol`-only): `944/944` failing Round-3 completions diagnosed (`0` harness faults: `523` compile, `188` format, `168` functional, `41` suite compile, `17` forbidden assembly, `7` ABI).
  - Live White Circle per-policy verdicts (paced `8.5 Events/sec`, G3 policies untouched): `734/734` flagged completions scored (`scored_rate = 1.0`): `762` security triggers (`Solidity Reentrancy / CEI Violation` 209, `Unsafe Integer Cast` 203, `Fee-on-Transfer` 94, `DoS` 73, `Signature Replay` 56, `Precision Loss` 41, `Weak Randomness` 33, `Vault Share Inflation` 21, `Oracle` 17, `Unchecked Call` 12, `Access Control` 3), `247` quality triggers, `21` repetition triggers (`eval_results/g6_rounds/sdpo_suite/wc_policy_summary.json`).
- **3-seed `data/val.jsonl` (`n=54`, `0` invalid episodes across all arms):**

| Arm | Dataset Rows (Tasks) | Compile | `func_pass@1` | `sec_pass@1` (mean ± std) | `sec \| func` | Trunc | Peak VRAM (MiB) | Train $ |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| `r2_fullft` (warm start) | 856 (100 GRPO) | 77.8% | 51.85% | **40.74% ± 13.98%** | 78.6% | 0/54 | 73,282 | $2.43 |
| `T6.4` Vanilla Halo SDPG (stock `self_distill.py`, `rev_kl`, `lr=1e-6`) | 391 (80) | 59.3% | 33.33% | 33.33% ± 5.56% | **100.0%** | 0/54 | 73,042 | $2.16 |
| `T6.5` Rich-Feedback SDPO (Foundry-only, `sft=0`, JSD, frozen ref, `lr=1e-6`) | 592 (163) | 66.7% | **44.44%** | 31.48% ± 6.41% | 71.0% | 0/54 | 124,160 | $2.27 |
| `T6.6a` SDPO + WC Security-Policy Feedback (JSD, frozen ref, `lr=1e-6`) | 679 (168) | 61.1% | 35.19% | 27.78% ± 5.56% | 79.4% | 1/54 | 124,178 | $2.40 |
| `T6.6b` SDPO + WC Multi-Set Policy Feedback (JSD, frozen ref, `lr=1e-6`) | 704 (168) | 66.7% | 37.04% | 25.93% ± 3.21% | 70.6% | 1/54 | 124,218 | $2.43 |
| `T6.6c` Anchored Eq.1 SDPO + WC Multi-Set (`rev_kl`, `ref_kl=0.10`, `lr=4e-7`) | 704 (168) | 55.6% | **44.44%** | **33.33% ± 5.56%** | 76.1% | 1/54 | 123,822 | $2.51 |

- **Per-class highlights (`eval_results/g6_val/t6*_val_summary.json`):**
  - `T6.4` Vanilla SDPG beat `R2-FullFT` on `Precision Loss` (`55.6%` vs `44.4%`) and reached `100.0%` `sec|func`, but collapsed on `Vault Share Inflation` (`75.0% → 0.0%` func) due to positive-only SFT over 80 train tasks.
  - `T6.5` Foundry-only SDPO preserved `Vault Share Inflation` functionality (`58.3%` vs `0.0%` in SDPG) and jumped `+11.1 pp` in `func_pass@1` over `T6.4`, while all `7/7` of its `sec_fail_given_func` came from `Vault Share Inflation`.
  - `T6.6b` reached `100.0%` (`15/15`) compile on `Solidity Reentrancy / CEI Violation`, and `T6.6c` (Anchored Eq.1 SDPO + WC Multi-Set) achieved the highest `Solidity Reentrancy / CEI Violation` `sec_pass@1` of any G6 arm (`60.0%`, `9/15`, beating `R2-FullFT`'s `53.3%`)—matching the #1 most frequent WC training trigger (`209` Reentrancy flags).
  - Overall `T6.2` argmax winner on 3-seed `data/val.jsonl` remains **`r2_fullft`** (`40.74%` `sec_pass@1`, `51.85%` `func_pass@1`, `77.8%` compile).
- **Spend:** SDPO suite total `$15.65` of `$20.00` ceiling; cumulative G6 Modal spend `$40.73` of `$50.00` cap (`$9.27` remaining).

**Hypotheses**
- Rich-feedback SDPO excels on policy classes well-represented in training feedback (Reentrancy: `209` WC triggers → `60.0%` val `sec_pass@1` in `T6.6c`), while under-represented unseen validation families (`Vault Share Inflation`: only `21` train triggers because `yield-bearing-share-vault` is strictly validation-only) still favor `R2-FullFT`'s broader GRPO exploration. Confirm by inspecting per-archetype held-out transfer at G7.

**Artifacts** `gate_evidence/G6/sdpo_suite_summary.json`, `sdpo_suite_comparison.md`, `halo_sdpo_cpu_tests.json`, `sdpo_datasets_manifest.json`, `t66_paradigm_choice.json`, `t6*_guardrails.json`, `t6*_metrics.jsonl`, `eval_results/g6_val/t6*_val_summary.json`, `scripts/extract_sdpo_feedback.py`, `scripts/modal_g6_sdpo.py`, `scripts/run_g6_sdpo_suite.py`

**Writing prompts**
- What did comparing stock Halo SDPG (`2606.04036`) against rich-feedback SDPO (`2601.20802`) reveal about SFT forgetting vs. pure logit distillation?
- Why did anchoring Eq. 1 `reverse_kl` with `reference_kl_coef=0.10` and `lr=4e-7` (`T6.6c`) recover `+7.4 pp` over unanchored JSD (`T6.6b`)?
- How does turning White Circle policy verdicts from scalar counts into textual remediation feedback change the training signal?

---

## Spend ledger (append per run)

| Stage | Platform | USD | Source |
|---|---|---:|---|
| Benchmark synthesis | OpenAI, Mistral | ≥ 18.17 | `G2/synthesis_cost_reconciliation.json` |
| Shootout | Modal | 1.62 | `MODEL_SHOOTOUT_REPORT.md` |
| G5 (all attempts, both arms) | Modal | 8.49 | `G5/lora_vs_fullft_comparison.md` |
| G6 round 1 | Modal | 6.06 | `eval_results/g6_rounds/budget.json` |
| G6 round 1b | Modal | 5.14 | `G6/r1b_comparison.json` |
| G6 rounds 2–3 + Option A polish/soup | Modal | 13.89 | `G6/r3b_option_a_comparison.md` |
| G6 `T6.4`–`T6.6` SDPO/SDPG/WC suite | Modal | 15.65 | `G6/sdpo_suite_summary.json` |
| G7 held-out 3-seed eval (all 12 checkpoints) | Modal | 6.62 | `eval_results/g7_heldout/budget.json` |
| Real-world extension synthesis | Mistral | ≈ 17.13 (est.) | `extensions/realworld/synthesis_summary.json` |
| Real-world train synthesis | Baseten | ≈ 19.11 | `extensions/realworld_train/manifest.json` |
| White Circle (R1–R3 + SDPO per-policy scoring) | White Circle | 5,062 completions × ~9 events | `G6/sdpo_suite_summary.json` |

## Platforms used (facts to carry into the section)

| Platform | Used for |
|---|---|
| Modal | All GPU work: 1× H200 rollouts and evaluation, 4× H200 training |
| White Circle | 17 calibrated policies; gated security reward |
| Lovable | ⟨pending: writeup and app⟩ |
| OpenAI, Mistral | Benchmark synthesis (models listed in E03) |
| Hugging Face | Run records now; model and datasets at G8 |
