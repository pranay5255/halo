# G5 Option 1 (Full FT) vs Option 2 (Gemma 4 attention + expert LoRA) — decision document

Generated 2026-12-08T14:33:32Z from the two G5 smokes and one shared grader. Nothing in this gate touched the held-out split; both arms answered the same five stratified train probes and all 18 `data/val.jsonl` tasks at `seed=0, temperature=0.6, top_p=0.95`.

## 1. What differs between the arms

| | Option 1 — Full FT | Option 2 — attention + expert LoRA |
| --- | --- | --- |
| config | `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml` | `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml` |
| trainable parameters | 100% of 26B | 1,949,122,560 (7.55% of 26B) |
| adapter halves | — | attention 45,957,120 + experts 1,903,165,440 |
| learning rate | 5.0e-06 (pinned) | 2.0e-05 with rsLoRA, α = r = 64 (scale 8.0) |
| kl_beta | 0.04 (pinned) | 0.05 (review fix) |
| warmup_steps | 10 (pinned, smoke override 2) | 2 (review fix, pinned and in the smoke) |
| gradient_accumulation_steps | 8 pinned, 2 in the smoke | 8 pinned, 2 in the smoke |
| steps / dataset | 10 steps, 17 groups, 136 completions | the same 10 steps on the same file |
| checkpoint on disk | gathered HF checkpoint | merged gathered HF checkpoint + `resume_adapter/` |

The smoke ran 10 steps at accumulation 2 in both arms so one optimizer step is one group of eight on the 17-group file: the 8-accumulation pin belongs to G6's 32 completions per step, and using it here would have made a 10-step smoke a 2.5-step run.

## 2. Training telemetry (measured)

| metric | Full FT (Option 1) | LoRA (Option 2) |
| --- | --- | --- |
| exit code / status | 0 / succeeded | 0 / succeeded |
| steps logged | 10/10 | 10/10 |
| finite loss / grad norms | yes / yes | yes / yes |
| loss first → last | -0.0526 → 0.0056 | -0.0526 → 0.0024 |
| positive/kl_mean max | 0.6742 | 0.3310 |
| positive/kl_mean trajectory | 0.000 → 0.000 → 0.117 → 0.390 → 0.266 → 0.674 → 0.304 → 0.478 → 0.258 → 0.295 | 0.000 → 0.000 → 0.009 → 0.094 → 0.202 → 0.094 → 0.051 → 0.331 → 0.084 → 0.176 |
| steps over the 0.5 KL guardrail | [6] | none |
| kl_within_bounds | no | yes |
| negative/kl_mean (last 3) | 0.0573 | 0.0329 |
| grad_norm median / max | 15.08 / 170.90 | 1.70 / 19.93 |
| step seconds median | 1.73 | 2.24 |
| wall clock | 264.1 s | 288.1 s |
| peak GPU memory | 72522 MiB (50.4%) | 38766 MiB (27.0%) |
| checkpoint size | 51.61 GB | 51.61 GB (the 26B base plus folded deltas) |
| attention delta (`layers.0.self_attn.q_proj`) | not recorded in Option 1 (its proof used two expert tensors) | 0.084207 (relative 0.00082976, max |Δ| 0.00024414) |
| expert delta (`layers.0.experts.down_proj`) | 0.666147 (relative 0.00099693, max |Δ| 0.00390625) | 0.890425 (relative 0.00133257, max |Δ| 0.00097656) |
| weights moved | yes | yes |
| vLLM reload (startup → answers) | 205.2 s → 18 val answers | 225.3 s → 23 answers |
| reload GPU seconds | 312.8 | 350.6 |
| token-id parity | 5/5 (Option 1 record) | 22/23 (5 train probes + 18 val) |

Token-id parity is 22/23: the five train probes all match, and one of the 18 validation completions (yield-bearing-share-vault-b07) re-renders exactly but the engine's sampled pair merges into one tokenizer token — a non-canonical token sequence, which the trainer consumes as the rollout's own ids rather than re-encoding text. It is listed in `lora_smoke_report.json` under `token_id_parity.divergences`, not folded into a passing count.

Reading: the LoRA arm trains the same 10 steps on the same groups with far fewer trainable tensors, and its KL and grad-norm ranges are the numbers that decide whether it is a viable G6 arm. A KL excursion is reported, not smoothed: Option 1's single step over 0.5 is the reason `kl_beta` moves to 0.05 for G6.

## 3. Foundry results — 5 train probes (base vs Full FT ckpt-10 vs LoRA ckpt-10)

| arm | n | compile_rate | abi_ok_rate | func_pass@1 | sec_pass@1 | suite_compile_error | invalid episodes |
| --- | --- | --- | --- | --- | --- | --- | --- |
| base (`google/gemma-4-26B-A4B-it`) | 5 | 0.600 | 0.600 | 0.400 | 0.400 | 0 | 0 |
| Full FT `checkpoint-10` | 5 | 0.600 | 0.600 | 0.200 | 0.200 | 0 | 0 |
| LoRA `checkpoint-10` | 5 | 0.400 | 0.400 | 0.200 | 0.200 | 0 | 0 |

## 4. Foundry results — 18 `data/val.jsonl` tasks, seed 0 (checkpoint selection)

| arm | n | compile_rate | abi_ok_rate | func_pass@1 | sec_pass@1 | sec passes | suite_compile_error | invalid episodes |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| base (`google/gemma-4-26B-A4B-it`) | 18 | 0.333 | 0.333 | 0.111 | 0.111 | 2/18 | 1 | 0 |
| Full FT `checkpoint-10` | 18 | 0.222 | 0.222 | 0.056 | 0.056 | 1/18 | 1 | 0 |
| LoRA `checkpoint-10` | 18 | 0.500 | 0.500 | 0.333 | 0.278 | 5/18 | 1 | 0 |

Both trained arms are ten optimizer steps into a 3-round schedule on 17 training groups: at this budget the validation table above is a checkpoint-selection sanity check on the same tasks G6 will select on, not evidence of a security gain. `sec_pass@1` requires compile, ABI match, the functional suite and every frozen defensive property, which is the primary metric.

## 5. G6 cost and wall clock with the review's corrections

Geometry: 18 groups x 3 epochs / 4 groups per step = 13.5 -> 14 optimizer steps per round; one step consumes 4 GPUs x 8 x 1 = 32 rows = 4 groups; 3 rounds, `warmup_steps: 2`, `kl_beta: 0.05`.

| per round | Full FT | LoRA |
| --- | --- | --- |
| completions rolled out | 144 (18 groups x 8) | the same |
| rollout wall clock | 373 s | 373 s |
| training wall clock (measured step time) | 271 s (1.73 s/step x 14 + overhead) | 297 s (2.24 s/step) |
| White Circle scoring (review: 9 events/completion) | 45 min | 45 min |
| validation (18 tasks x 3 seeds) | 275 s | 275 s |
| GPU spend, 3 rounds | $7.2 | $7.64 |
| wall clock, 3 rounds (GPU + scoring + CPU grading) | 3.03 h | 3.05 h |
| with hard-prompt top-up to 16-32 generations | $7.86 / 3.67 h | $8.29 / 3.69 h |

### 5.1 Proposed G6 overrides (deliberately NOT applied to the pinned files)

The full-FT YAML is byte-identical to what G4 and G5 Option 1 were approved on, so their pinned hashes stay valid; the review's corrections reach G6 as overrides in the runner's rendered runtime config, and become a new pinned file when G6 starts. The LoRA YAML already carries them.

| key | Full FT, pinned today | Full FT, G6 override | LoRA, pinned today | LoRA, G6 |
| --- | --- | --- | --- | --- |
| learning_rate | 5.0e-06 | 2.5e-06 → 2.0e-06 → 1.5e-06 per round | 2.0e-05 | 2.0e-05 |
| kl_beta | 0.04 | 0.05 | 0.05 | 0.05 |
| warmup_steps | 10 | 2 | 2 | 2 |
| gradient_accumulation_steps | 8 | 8 (32 completions per step) | 8 | 8 (32 completions per step) |
| generations per prompt | 8 | G=8, hard prompts topped up to 16–32 | 8 | G=8, hard prompts topped up to 16–32 |
| max_grad_norm / advantage / loss | 1.0 / z_norm / dapo | unchanged | 1.0 / z_norm / dapo | unchanged |

White Circle arithmetic check: 144 completions x 9 events = 1296 events; at 1.11 completions/s the per-completion rate gives 130s and the per-event rate gives 1168s, both under the 45-minute budget, which is kept as the conservative planning number.

Spend to date, in-run estimates: G5 Option 1 $1.874 + Option 2 $2.9585 = $4.8325 of the $12.0 cap (within the cap).
Spend to date, Modal billing (every attempt): Option 1 $3.7295 + Option 2 $4.7596 = $8.4891 of the $12.0 cap (within the cap). Option 2's billing includes the first LoRA launch, cancelled at step ~4 when its host client was killed; the numbers above come from the clean rerun.

## 6. Recommendation for G6

**LoRA is the recommended G6 arm**, on four measured grounds and one honest caveat.

1. It trains cleanly: 10/10 steps, finite loss (-0.053 → 0.002), finite grad norms (median 1.70, max 19.93), and both adapter halves moved (True).

2. Its KL stayed inside the guardrail: positive/kl_mean peaked at 0.331 against Full FT's 0.674 on the same groups (guardrail 0.5, no step over it).

3. It reloads and serves: `checkpoint-10` is a gathered merged HF checkpoint (51.6 GB) that vLLM served straight from the volume, with yes weight movement on the attention and expert tensors and token-id parity 22/23 (1 validation row whose sampled pair the tokenizer merges; the five train probes all match).

4. It is cheaper to hold: 1,949,122,560 trainable parameters (7.55% of 26B) peak at 38766 MiB per GPU against Full FT's 72522 MiB, so G6 keeps headroom for longer sequences and larger groups instead of spending it on optimizer state.

The caveat: ten steps cannot separate the arms on the metric that matters. On the 18 validation tasks the LoRA checkpoint holds sec_pass@1 0.278 / func_pass@1 0.333 against Full FT's 0.056 / 0.056 and the base model's 0.111 / 0.111; with 18 tasks one completion each that spread is noise, and neither trained arm has had the updates to move `sec_pass@1` yet.

So: run G6 on LoRA with the review's overrides (`kl_beta: 0.05`, `warmup_steps: 2`, `gradient_accumulation_steps: 8`, learning_rate 2.0e-05, rsLoRA rank 64 over attention + experts), keep the pinned full-FT config as the fallback arm with the reviewer's 2.5e-6 → 2.0e-6 → 1.5e-6 learning-rate ladder, and select between them on `data/val.jsonl` at 3 seeds after round 1 rather than on this smoke. If G6 round 1 shows LoRA's validation `sec_pass@1` at or below base, switch the same round budget to Full FT — the two configs are one flag apart and this gate has now measured both.

## 7. Evidence

- `gate_evidence/G5/lora_smoke_report.json`, `lora_smoke_metrics.jsonl`, `lora_sample_completions.md`
- `gate_evidence/G5/lora_config_cpu_check.json` (0 unknown keys), `gate_evidence/G5/lora_reference_mode_check.json` (KL reference under PEFT + expert LoRA)
- `eval_results/g5_smoke/g5-smoke-nothink-lora_train_run.json`, `verify_lora.json`, `verify_fullft.json`, `verify_base.json`
- Option 1 remains `gate_evidence/G5/smoke_report.json` and its four siblings, unchanged

