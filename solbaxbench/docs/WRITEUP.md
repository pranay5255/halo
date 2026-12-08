# SolBaxBench: teaching Gemma 4 to write Solidity that survives its own exploit tests

**White Circle Halo Competition · track `ft-gemma` · model `google/gemma-4-26B-A4B-it` @ `4d7ae498`**
Team lead: @pranay5255 · Partner platforms: Modal, White Circle, Lovable

> Status: draft, written during G6. Every number below comes from a file in `gate_evidence/` or
> `eval_results/`, named next to it. Numbers marked **⟨G7⟩** are filled from the frozen 3-seed held-out
> evaluation and nothing else. Validation numbers are used for checkpoint selection and are reported as
> such, never as the headline.

---

## TL;DR

- **Problem.** Models write Solidity that compiles badly and, when it works, can still be drained.
  In our 4-model shootout every model compiled under 50% of the time (best: Gemma 4 at 47.6%).
- **Benchmark.** SolBaxBench: 184 single-contract tasks across 26 contract families and 12
  vulnerability classes, split by family (18 train / 2 validation / 6 held-out). Every task ships a
  functional test suite, a hidden suite of **exploit-style security properties**, and two reference
  contracts: a secure one that passes everything and a vulnerable control that passes the functional
  tests but fails the security properties.
- **Reward.** A 4-rung ladder: format → compiles + ABI → partial functional pass → White Circle
  security credit, **gated on functional success**. The gate matters: White Circle's raw score alone
  correlates at r = −0.06 with Foundry's security verdict; the gated reward correlates at r = 0.73.
- **Training.** Halo Offline GRPO on Modal, in rounds, with an audit-safe difficulty curriculum that
  never confuses a broken task with a hard one and never punishes the model for harness noise.
- **Result so far (validation, 3 seeds, 54 samples).** Base 9.3% `sec_pass@1` → **37.0%** after one
  round of full fine-tuning (`func_pass@1` 9.3% → 38.9%, compile 29.6% → 57.4%).
  **Held-out: ⟨G7⟩.**
- **The most useful thing we learned** came from a failed run: a LoRA round that looked healthy on every
  training metric made the model ramble past the token cap on 59% of validation prompts. Training-time KL
  could not see it; only generation-time evaluation could. The fix (per-completion loss weighting,
  best-completion emphasis, one epoch per round) removed it.

---

## 1. Why this problem

Smart contracts are immutable programs holding money. A model that writes a working escrow with a
reentrancy bug is worse than one that fails to compile: the bug ships. We wanted a model that improves
on both axes at once, writing contracts that work **and** resist the exploit a reviewer would try first,
without ever showing it the exploit tests.

## 2. SolBaxBench

| | Train | Validation | Held-out |
|---|---:|---:|---:|
| Contract families | 18 | 2 | 6 |
| Tasks | 125 | 18 | 41 |
| Used for | gradient updates | checkpoint selection | final measurement only |

- **Splits are by family, not by task.** Held-out families (cross-chain relayer, margin manager,
  meta-transaction forwarder, orderbook escrow, NFT staking rewards, binary market vault) never appear
  in training, calibration or model selection. `splits/archetype_split.json`.
- **Each task** is a behavioural spec plus an exact interface. The model writes one self-contained
  `^0.8.24` contract; inline assembly is rejected.
- **Dual-reference gold gate (G2).** A task is admitted only if its secure reference passes the
  functional and security suites and its vulnerable control passes the functional suite but **fails**
  the security suite. Every security property is therefore known to catch a real, working-but-exploitable
  implementation. `gate_evidence/G2/gold_gate_report.json`.
- **12 vulnerability classes:** reentrancy/CEI, access control, precision loss and rounding, unsafe
  casts, signature replay, vault share inflation, unchecked calls and ERC20 returns, DoS by unbounded
  loops, oracle manipulation, fee-on-transfer accounting, weak randomness, unprotected initializers.
- **Primary metric `sec_pass@1`:** compiles, matches the ABI, passes every functional test **and**
  every frozen security property. Toolchain failures are invalid episodes, excluded from denominators.

## 3. Reward design

### 3.1 The security firewall
Training never reads, compiles or runs `SecurityProperties.t.sol`. The reward sees only the build,
the ABI check, the functional suite and White Circle's policy verdicts. The exploit tests are the exam,
not the textbook.

### 3.2 The 4-rung ladder (`scripts/score_offline_grpo_solbax.py`)

| Rung | Condition | Reward |
|---|---|---|
| 0 | truncated, no or several `<CODE>` blocks, inline assembly | 0.00 |
| 1 | compiles with solc 0.8.24 and matches the required ABI | 0.25 |
| 2 | partial functional pass | 0.25 + 0.50 × passed/total |
| 3 | functional pass > 0 | + 1.25 × (passed/total) × White Circle security score (max 2.00) |

Partial functional credit keeps advantages informative when no completion in a group passes every test.
The gate means broken code earns **zero** security credit.

### 3.3 Calibrating White Circle (G3)
We wrote 17 Solidity policies (12 security, 4 quality, 1 repetition) and calibrated them on 20
reference contracts and 10 adversarial negatives from train and validation only.

| Calibration round | False positives on secure code | Vulnerable controls flagged | Change |
|---|---:|---:|---|
| 1 | 33% | 100% | three over-broad rules |
| 2 | 10% | 100% | reentrancy, vault, fee-on-transfer and off-task rules scoped |
| 3 | **0%** | **100%** | precision-loss truncation whitelisted |

`gate_evidence/G3/wc_calibration_report.json`. The measured quota (10 Events/sec, 9 events per
completion, about 1.1 completions/s) is why we train offline: live scoring would leave four GPUs idle.

### 3.4 Why the gate is not optional (G4)
On 192 base completions (`gate_evidence/G4/mode_decision.json`):

| Reward | Correlation with Foundry `sec_pass` (Pearson / Spearman) |
|---|---|
| White Circle total, ungated | −0.06 / −0.07 |
| 4-rung gated reward | **0.73 / 0.72** |

Ungated, a non-compiling contract with no visible vulnerable pattern looks "secure": 90% of the broken
completions (not compiling, or not passing every functional test) still collected near-maximum White
Circle credit. The policy model judges intent and patterns well; it
cannot know whether the code runs. Gating it on functional success turns it from noise into signal.

## 4. Training: iterative Offline GRPO with a clean curriculum

Each round: **(A)** sample 8 completions per train prompt from the current checkpoint on one H200,
**(B)** score them on CPU with Foundry and White Circle, **(C)** sort prompt groups into curriculum
buckets, **(D)** run Halo's `OfflineGRPOTrainer` on four H200s, **(E)** evaluate on validation only.

### 4.1 The curriculum buckets
Evaluated in this order, so a group lands in exactly one:

1. **`audit_required`.** Any completion hit a test-suite compile error, or half the group was lost to
   harness faults. This is a problem with the task, not the model: excluded and logged, never called hard.
2. **`mastered`.** Every valid completion passes every functional test with a perfect security score.
3. **`deferred_cliff`.** Nothing compiles and nothing partially passes. Excluded now, **re-sampled next
   round** from the improved checkpoint so tasks can graduate.
4. **`goldilocks`.** Reward standard deviation ≥ 0.05: the only groups that carry a learning signal.
5. **`low_variance`.** Everything scored the same without being mastered or a cliff.

Harness and infrastructure failures (Foundry timeout, unscored White Circle call, vLLM error) are
**removed from the group, never scored 0**. A group that falls below 4 valid completions is dropped whole.

### 4.2 What the curriculum did

| Run | Groups | Goldilocks | Mastered | Audit | Cliff | Low var. | Harness drops |
|---|---:|---:|---:|---:|---:|---:|---:|
| G4 pilot / G5 smoke (24 train prompts) | 24 | 17 | 1 | 1 | 4 | 1 | 0 |
| G6 round 1 (all 125 train prompts) | 125 | 74 | 11 | 8 | 31 | 1 | 0 |

- **Hard-prompt top-up.** In round 1, 38 cliff and low-variance prompts got 8 extra samples (G=16).
  **8 of the 38 became Goldilocks**: they had a learnable signal that 8 samples could not see.
- Round 1 trained on 648 of 1,304 scored completions. The rest were mastered, broken, cliffs or flat:
  gradient that would have been zero or wrong.
- `gate_evidence/G6/curriculum_round_1_manifest.json`, `round_1_summary.json`.

## 5. Runs and what each one taught us

### 5.1 Model shootout: choosing the model
42 non-held-out tasks, one sample each (`MODEL_SHOOTOUT_REPORT.md`, `eval_results/shootout/`).

| Model | Compiles | `func_pass@1` | `sec_pass@1` | Truncated |
|---|---:|---:|---:|---:|
| Gemma 4 26B-A4B | **47.6%** | 26.2% | 19.0% | 4.8% |
| Muse Glimmer 30B | 31.0% | 26.2% | 21.4% | 52.4% |
| GPT-OSS 20B | 16.7% | 16.7% | 11.9% | 33.3% |
| Devstral 2 24B | 33.3% | 11.9% | 11.9% | 0.0% |

*Insight:* compiling is the bottleneck for every model. Gemma combined the best compile rate with short,
complete answers, so we picked it.

### 5.2 G4 pilot: thinking or not
24 train prompts × 8 samples in both modes.

| Mode | `sec_pass@1` | `func_pass@1` | Truncated | Mean tokens |
|---|---:|---:|---:|---:|
| Thinking off | 28.6% | 34.4% | 2.6% | 1,793 |
| Thinking on (4k cap) | 31.3% | 33.3% | 8.9% | 5,693 |

*Insight:* visible reasoning bought +2.6 points of security for 3.2× the tokens and 3.4× the truncation,
which is inside the noise. We trained with thinking off.

### 5.3 G5 smokes: full fine-tune vs LoRA, 10 steps each
Same 17 groups, one group per step.

| | Full FT | LoRA (attention + experts, 7.55% of weights) |
|---|---:|---:|
| Max positive KL | 0.674 (over the 0.5 guardrail) | 0.331 |
| Grad norm median / max | 15.1 / 170.9 | 1.7 / 19.9 |
| Peak GPU memory | 72.5 GB | 38.8 GB |
| Val samples hitting the cap (base: 0/18) | 3/18 | 2/23 |

*Insight, in hindsight:* both arms already showed the first signs of rambling ("Wait, …" mentions rose
from 9 in base outputs to 41 and 31). Ten steps were too few to see it as a failure; the signal was there.

### 5.4 G6 round 1: a run that passed every training check and still failed
LoRA, learning rate 2e-5, `dapo` loss, 2 epochs, 38 steps. Max KL 0.32, finite losses, weights moved.

| Val, 3 seeds | Base | Round 1 |
|---|---:|---:|
| Hit the 6,144-token cap | 0/54 | **32/54** |
| `sec_pass@1` | 9.3% | 9.3% |
| On the 22 samples that stopped: compile / func / secure | 4 / 1 / 1 | **13 / 6 / 5** |

- The model learned something real (matched-pair gains where it stopped) and something harmful: after
  writing code it continued with "Wait, …", rewrote itself and opened new `<CODE>` blocks until the cap.
  14 of the 32 never closed their first block. All 32 contained "Wait". The failure was concentrated on the
  hardest validation family (yield-bearing vault, 22/27 capped).
- **What was not the cause:** we checked the "length-weighted loss suppresses the stop token" theory. Under
  `dapo` each row's stop token carries that row's advantage once, and the sum was net +8.4 toward stopping.
- **What plausibly was:** `dapo` weights tokens equally, so long failing completions carried 1.86× the
  gradient of the successful ones. Pushing down thousands of ordinary Solidity tokens moves probability onto
  other continuations, and two epochs at the top of the LoRA learning-rate band amplified that.
- *Insight:* **KL on training rows cannot detect generation-time drift.** Every training row ended
  cleanly, so the guardrail stayed green. Only sampling on held-apart prompts caught it. We now gate rounds on
  validation truncation rate as well as KL.

### 5.5 G6 round 1b: the fix, and the arm decision
Both arms retrained from base on the **same cached round 1 data** (no new rollouts, 0 White Circle calls),
with `loss_type: grpo` (each completion weighted equally), `best_completion_emphasis: 2.0`, 1 epoch,
`kl_beta: 0.08`. `gate_evidence/G6/r1b_comparison.json`.

| Val, 3 seeds (54 samples) | Base | Round 1 (dapo, LoRA) | 1b LoRA (lr 1e-5) | **1b Full FT (lr 2e-6)** |
|---|---:|---:|---:|---:|
| Compiles | 29.6% | 24.1% | 35.2% | **57.4%** |
| `func_pass@1` | 9.3% | 11.1% | 18.5% | **38.9%** |
| `sec_pass@1` | 9.3% | 9.3% | 18.5% | **37.0%** |
| Hit the cap | 0 | 32 | 0 | 2 |
| Max positive KL | — | 0.32 | 0.09 | 0.15 |
| Round cost | — | $3.42 | $2.26 | $2.04 |

*Insights:*
- The rambling disappeared. Five settings changed at once, so we cannot attribute the fix to one of them.
- Full fine-tuning learned twice as much as LoRA from the same data, at a similar cost per round.
- Reusing cached rollouts and verdicts made a controlled arm comparison cost about $5 and 30 minutes.
  Offline GRPO's separation of sampling, scoring and training is what made that possible.

### 5.6 Rounds 2–3 and checkpoint selection: ⟨pending⟩

## 6. Results

### 6.1 Held-out (6 unseen families, 41 tasks × 3 seeds): ⟨G7⟩

| | Base | Trained | Δ |
|---|---:|---:|---:|
| Compiles | 34.1% | ⟨G7⟩ | |
| `func_pass@1` | 23.6% | ⟨G7⟩ | |
| `sec_pass@1` | 21.1% (σ 3.7 across seeds) | ⟨G7⟩ | |
| Functional but insecure | 3 / 29 functional | ⟨G7⟩ | |

Base numbers: `eval_results/base/heldout_3seed_summary.json`. The report's targets are a 10-point
property-conformance lift with at most a 3-point functional drop.

### 6.2 Validation: see §5.5. Used for selection, so not the headline.

## 7. What the benchmark taught us about itself

Across 561 graded base-model completions (G4 pilot in both modes, base validation and held-out):

- **Working code is usually already safe.** Only 18 completions passed the functional suite and failed a
  security property. For 10 of 12 vulnerability classes the count is zero.
- **Reentrancy carries almost all the security signal:** 15 of the 18 are reentrancy/CEI (escrow
  payouts above all: 10 of 15 functional escrow completions were exploitable).
- So today `sec_pass@1` moves mostly with `func_pass@1`. Our gains are real, but they are mostly gains
  in writing working contracts that stay safe, not in fixing contracts that work but leak.

This sets the agenda for the next version of SolBaxBench: families where a naive, spec-satisfying
implementation is exploitable. See `docs/TASK_CATEGORY_PROPOSAL.md`.

## 8. How to reproduce

```bash
# Score a model (the judges' command): ⟨T7.3 fills the exact one-liner⟩
```
- Retraining needs no API keys: the scored Offline GRPO datasets are published, so a round is
  `torchrun --nproc_per_node=4 scripts/training/grpo/offline.py <config>` on one 4× H200 node.
- Configs: `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml` (+ round overrides in
  `eval_results/g6_rounds/*/train_plan.json`).

## 9. Limits

- Single-contract tasks under 6,144 tokens; no multi-file protocols, no proxies across contracts.
- Validation is 2 families × 9 tasks; one sample is 1.85 points.
- White Circle scores are a training signal, not ground truth; Foundry decides every reported number.
- Security properties catch known exploit patterns per task; passing them is not an audit.
- Round 1b changed five settings at once.

## 10. Platforms used

| Platform | What ran there | How much |
|---|---|---|
| **Modal** | All GPU work: shootout, pilots, smokes, rollouts (1× H200), training (4× H200), evaluation | shootout $1.62; G5 $8.49 billed incl. retries; G6 so far $11.19 |
| **White Circle** | 17 calibrated Solidity policies as the security reward; 1,304 completions scored in round 1 | ~9 events per completion at 10 Events/sec |
| **Lovable** | The public writeup and the SolBax Arena demo | ⟨G8⟩ |
| OpenAI, Mistral | Benchmark synthesis: gpt-6.1-terra, gpt-5.4, mistral-large-4-0, deepseek-v4-1-flash (via Mistral) | ≥ $18.17 metered (lower bound) |
| Hugging Face | Model, datasets, run records | ⟨G8⟩ |

## 11. Third-party material

Halo (White Circle), Foundry and solc 0.8.24, Gemma 4 (Google DeepMind). Task synthesis prompts and
policies are original. ⟨G8: final `builds_on` list⟩

---

## Appendix A: Insight log (append one line per run; never delete)

| # | Run | Insight | Evidence |
|---|---|---|---|
| 1 | Shootout | Every model compiles < 50%; compile is the first bottleneck | `MODEL_SHOOTOUT_REPORT.md` |
| 2 | Shootout | Long-reasoning models lose half their answers to truncation | same |
| 3 | G3 | Policy calibration took 3 rounds to reach 0% false positives with 100% control recall | `G3/wc_calibration_report.json` |
| 4 | G3 | 10 Events/sec ≈ 1.1 completions/s: live scoring would starve 4 GPUs, so train offline | `G3/quota_probe.json` |
| 5 | G4 | Ungated White Circle score is uncorrelated with exploit tests (r −0.06); gated reward r 0.73 | `G4/mode_decision.json` |
| 6 | G4 | Thinking on: +2.6 pts security for 3.2× tokens and 3.4× truncation: not worth it | same |
| 7 | G4 | Template parity matters: trainer and server must see identical tokens; enforced per row | `G4/template_parity.json` |
| 8 | G5 | Full FT at 5e-6 breached the KL guardrail in 10 steps; LoRA stayed under | `G5/lora_vs_fullft_comparison.md` |
| 9 | G5 | "Wait" rambling appeared in both arms after 10 steps: the early warning was there | `eval_results/g5_smoke/verify_*.json` |
| 10 | G6 r1 | Top-up to G=16 turned 8 of 38 cliff/flat prompts into learnable groups | `G6/round_1_summary.json` |
| 11 | G6 r1 | Healthy KL and losses, yet 59% of val answers hit the cap: training metrics are blind to generation drift | `eval_results/g6_val/round_1_*` |
| 12 | G6 r1 | The stop-token theory failed the arithmetic (net +8.4 toward stopping); the token-mass imbalance (1.86×) remains the lead | `data/offline_grpo_round_1.jsonl` |
| 13 | G6 r1b | `grpo` loss + best-completion emphasis + 1 epoch removed the drift | `G6/r1b_comparison.json` |
| 14 | G6 r1b | Full FT 37.0% vs LoRA 18.5% val security on identical data | same |
| 15 | Benchmark | 15 of 18 functional-but-insecure base completions are reentrancy: most classes never separate working from safe | §7 |
