# SolBaxBench Meta Cycle (`MG1`–`MG8`) — Execution Task Specification (`MT1.1`–`MT8.5`)

This runbook governs the **Meta Cycle (`MG1`–`MG8`)** for **SolBaxBench** (`ft-meta`,
`meta-models/Muse-Glimmer-30B@1297fd7dfeac4598948a5d15886968435c81c2b7`, White Circle Halo Competition, Dec 13, 2026
cutoff).

The Meta Cycle is a **controlled apples-to-apples comparison against the Final Cycle (`FG1`–`FG8`)**. Muse Glimmer is a
**dense 29.78B vision-language model** (`MuseGlimmerForConditionalGeneration`: 26.51B text decoder, 1.92B tower and
projector, 1.34B untied head over a 202,048-token vocabulary) trained against `google/gemma-4-26B-A4B-it@4d7ae498` (MoE,
26B total / 4B active). Everything that defines the task is **inherited unchanged**: the exact frozen `FG1`–`FG3`
datasets (`splits/final_family_split.json`, `data/final/{train,val,heldout}.jsonl`), the zero-hint prompt contract, the
17 White Circle `halo-grpo` policies and the offline Foundry `E1–E5` grader. `MG1`–`MG3` are therefore `PASS` by
inheritance, with the frozen SHA-256 hashes recorded in `meta_gates.json`.

All v1 (`gates.json`, `G0`–`G7/`) and Final Cycle (`final_gates.json`, `FG1`–`FG8/`) artifacts remain strictly untouched
and archived as provenance. The Meta Cycle never edits them.

---

## Mandatory Fail-Closed Operating Protocol

1. **One Meta Gate at a Time:** Execute strictly in order (`MG4` → `MG5` → `MG6` → `MG7` → `MG8`). Never begin `MG(n+1)`
   until `MG(n)` has `status == "PASS"` and `pranay5255`'s explicit verbal approval recorded in `meta_gates.json`.
   `MG1`–`MG3` are inherited `PASS`; `MG4` is the active gate; `MG5`–`MG8` are `LOCKED`.
2. **Hard No-Go Invariants:**
   - **Zero held-out leakage:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks) is
     NEVER touched for training, policy tuning, prompt tuning, `reasoning_effort` selection, or checkpoint selection.
     `MG4` records **aggregate-only** base dictionaries; the trained comparison is reserved for `MG7`. Individual
     held-out completions are never printed, quoted or inspected — for `Muse Spark 1.3` no held-out completion text is
     saved into evidence either.
   - **Zero security-suite leakage:** `SecurityProperties.t.sol` and `ReferenceSecure.sol` never enter training rewards,
     SDPO hints, `muse-spark-1.3` prompts, or critique/peer feedback of any kind.
   - **Zero inheritance drift:** `MG1`–`MG3` reuse the frozen `FG1`–`FG3` files byte for byte; their hashes are pinned in
     `meta_gates.json` and re-verified by `tests/test_mg_harness.py`. No Meta task may rewrite a `FG` dataset, split,
     policy file or evidence packet, nor any `G0`–`G7` file.
   - **Zero secrets & <10 MB git files:** no Meta/White Circle/HF keys in git, logs, evidence or release artifacts; no
     committed file >10 MB; never push to `public` until `MG8` PASS.
   - **Zero paid spend before approval:** every GPU task names its container shape and projected cost, and no GPU
     container launches before the gate that owns it is approved.

---

## Stage `MG1` — Inherited Frozen 61-Family Split & Verifier Contract

- **Gate ID:** `MG1` | **Status:** `PASS` (`inherited_from: "FG1"`) | **Paid GPU:** None | **Conditional Pass:** NOT ALLOWED
- **`MT1.1` — Re-verify the frozen unified split, not re-derive it:** `splits/final_family_split.json` holds the same
  `275` gold-gated tasks over `61` disjoint families in `33` train families / `184` tasks, `10` val families / `43` tasks
  and `18` untouched real-world held-out families / `48` tasks that the Gemma 4 Final Cycle trains and evaluates on.
  The Meta Cycle adds **no** task, drops **no** task and renames **no** family, so the comparison is per-task paired.
- **`MT1.2` — Re-assert the verifier contract:** the zero-hint prompt linter and the offline `E1–E5` Foundry verifier are
  the ones `FG1` froze; `MG4` runs them through the **unmodified** `scripts/eval_solbaxbench.py`.
- **Required evidence:** `splits/final_family_split.json`
  (`99c69026ca19d3ad59e57bb6975076591135386f7b8c9966008f418591f1b620`).
- **No stop:** inherited `PASS`; `pranay5255`'s `FG1` decision covers it.

---

## Stage `MG2` — Inherited Frozen Gold-Gated Datasets

- **Gate ID:** `MG2` | **Status:** `PASS` (`inherited_from: "FG2"`) | **Paid GPU:** None | **Conditional Pass:** NOT ALLOWED
- **`MT2.1` — Bind to the frozen datasets, not to a copy:** `data/final/train.jsonl` (`184` prompts, zero gold code,
  zero tests, zero vulnerability labels), `data/final/val.jsonl` (`43`), `data/final/heldout.jsonl` (`48`). The hashes in
  `gate_evidence/FG2/dataset_manifest.json` are the ones Meta arms read and the ones `meta_gates.json` pins.
- **`MT2.2` — Keep the holds:** Muse Spark's ceiling shootout, the `reasoning_effort` A/B pilot, `MG6` selection and
  `MG8` release all read `val` for decisions and `heldout` for aggregate reporting only.
- **Required evidence:** `gate_evidence/FG2/gold_gate_report.json`
  (`3b794725e1997174306d6a5e4e98632370a8ae58112b1b789b91fa2b83f28579`),
  `gate_evidence/FG2/dataset_manifest.json` (`1f2fa9d4d92ddaf7d7c6cc5666df357e8ae12f301353deb16faf6535cd0460fc`),
  `data/final/train.jsonl` (`00a55555e18615a2549dcd5c10ecb98282ba15fc415ea1c3e46ccf334958aacc`),
  `data/final/val.jsonl` (`88d36a586abbc9669f8b7b97cee6d8cc7f4a9069bf9a69ee70e9c455f0715420`),
  `data/final/heldout.jsonl` (`a25d67e83395fae1a9fa0eda3a9d001cf19743697f9859ceddb1e7917e8c7058`).
- **No stop:** inherited `PASS`.

---

## Stage `MG3` — Inherited White Circle `halo-grpo` 17-Policy Integrity & Calibration

- **Gate ID:** `MG3` | **Status:** `PASS` (`inherited_from: "FG3"`) | **Paid GPU:** None | **Conditional Pass:** NOT ALLOWED
- **`MT3.1` — Reuse the synced condition:** the `halo-grpo` condition's `17` policies (`12` security, `4` quality,
  `1` repetition) mirrored in `policies/solidity_policies.json` are the reward Meta arms score against. No Meta task
  re-syncs, adds or removes a policy.
- **`MT3.2` — Reuse the calibration:** the `FG3` separation checks (`scored_rate == 1.0`, `control_flag_rate >= 0.80`,
  `secure_false_positive_rate <= 0.20`, separation `>= 0.15`, adversarial mean `<= 0.25`) hold for the `FG` `train` +
  `val` distribution the Meta arms also train and validate on. Meta arms add a `Muse Spark 1.3` **critique/verified
  peer** signal, which is a prompt-side artefact and never a policy.
- **Required evidence:** `policies/solidity_policies.json`
  (`6a441f7b7629abef18e8621b8b170abef5871d158772b9a495d35c77f4822fb8`),
  `gate_evidence/FG3/policy_check.json` (`4c5769f1a74b787db47d17aaca6e7d95f2ca74620adab072c67743dbb63f1ab4`),
  `gate_evidence/FG3/wc_calibration_report.json` (`1b9e656219c6f4e5ab9911ea54d2bad12a9d75454e92592a39abe2958d50a883`).
- **No stop:** inherited `PASS`.

---

## Stage `MG4` — `Muse Spark 1.3` Eval Ceiling, `reasoning_effort` A/B Pilot & Frozen 3-Seed Glimmer Baselines

- **Gate ID:** `MG4` | **Status:** `IN_PROGRESS` | **Paid GPU:** Yes (`Muse Spark 1.3` API calls + `2× 1× H200` pilot
  + `1× 1× H200` baselines, `~$8–$12` + API credits) | **Depends On:** `MG3` | **Conditional Pass:** NOT ALLOWED
- **`MT4.1` — `Muse Spark 1.3` frontier ceiling shootout (API, no GPU):**
  `PYTHONPATH=. .venv/bin/python -m scripts.run_mg4_spark_shootout --splits val,heldout --model muse-spark-1.3
  --max-tokens 16384 --concurrency 6`.
  - `https://api.meta.ai/v1/chat/completions`, `temperature=0.6`, `top_p=0.95`, `META_MUSE_API_KEY` read from the
    environment or the ignored `.env` and never printed or logged.
  - `data/final/val.jsonl` (`43`) is inspected per task; untouched `data/final/heldout.jsonl` (`48`) is
    **aggregate-only** — no held-out completion text is printed or saved.
  - Resumable JSONL cache under `eval_results/meta/spark_shootout/{split}_raw.jsonl`, so an interrupted session never
    re-bills a completion. Answers whose `content` is `None` (reasoning exhausted `max_tokens`) are recorded and counted
    as truncations instead of crashing the run; `usage.completion_tokens_details.reasoning_tokens` is captured.
  - Graded by the unmodified `scripts/eval_solbaxbench.py` (`--seeds 0 --concurrency 8`, offline Foundry `solc 0.8.24`).
  - **Output:** `gate_evidence/MG4/muse_spark_1_3_eval_ceiling.json`.
- **`MT4.2` — `Muse-Glimmer-30B` `24×4` `reasoning_effort` A/B pilot:** two parallel `1× H200` vLLM containers
  (`low` vs `medium`, `max_tokens=8192`, `T=1.0`, `top_p=0.95`, `G=4` seeds `0..3` → `96` completions per arm) on the
  **exact 24 stratified `FG4` train pilot tasks** (`gate_evidence/FG4/base_variance_pilot.json`'s `pilot_task_ids`).
  - Grades both arms on CPU: offline Foundry `E1–E5` diagnostic plus the live White Circle `halo-grpo` TI-2 reward
    (paced at `8.5` Events/sec, persistent cache `eval_results/meta/wc_cache.jsonl`).
  - Checks template/token parity: the engine emits `<|start|>assistant`, reasoning lands in `reasoning_content` and
    closes on `<|eom|>`, and `jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja` re-renders the same
    `to=self` / `to=user` turn.
  - Locks the winning `reasoning_effort` (higher `sec_pass@1` with `< 20%` truncation and more non-degenerate TI-2
    groups) before any held-out work.
  - **Outputs:** `gate_evidence/MG4/glimmer_effort_pilot.json`, `gate_evidence/MG4/mode_decision.json`,
    `eval_results/meta/base/mg5_smoke_offline_grpo.jsonl` (winning arm's active 3-column Offline GRPO smoke file,
    `reasoning_content` preserved so a Glimmer turn trains `to=self` **and** `to=user`).
- **`MT4.3` — Frozen 3-seed `Muse-Glimmer-30B` baselines:** one `1× H200` `eval_batch` session at the locked
  `reasoning_effort`, `max_tokens=8192`, `T=0.6`, `top_p=0.95`, seeds `0,1,2`, generating `data/final/val.jsonl`
  (`43×3 = 129`) and untouched `data/final/heldout.jsonl` (`48×3 = 144`) in one container; graded locally by the
  unmodified evaluator.
  - **Outputs:** `eval_results/meta/base/val_summary.json`, `eval_results/meta/base/heldout_3seed_summary.json`
    (aggregate only for held-out).
- **✋ STOP at `MG4 = PENDING_HUMAN_REVIEW` and await `"PASS MG4 — proceed to MG5"` (first Meta GPU-spend boundary).**

---

## Stage `MG5` — Dense Integration Smoke (`H200:4` LoRA vs `B200:4` FullFT) & Cost Lock

- **Gate ID:** `MG5` | **Status:** `LOCKED` | **Paid GPU:** Yes (`H200:4` LoRA `~$2`, `B200:4` or `H200:8` FullFT
  feasibility `~$5–$8`) | **Depends On:** `MG4` | **Conditional Pass:** NOT ALLOWED
- **`MT5.1` — 10-step Offline GRPO smoke** on the `MG4` winning arm's `eval_results/meta/base/mg5_smoke_offline_grpo.jsonl`
  (`mg_grpo_smoke_h200x4`), with per-step `loss`, `kl`, `grad_norm` and `learning_rate` read out of
  `modal_mg_runner._parse_step_metrics`.
- **`MT5.2` — 5-step Patched Halo SDPO smoke** (`mg_sdpo_smoke_h200x4`) against the frozen reference, same rows.
- **`MT5.3` — Dense LoRA feasibility on `H200:4`** (`lora_r 64 / alpha 64 / use_rslora`, the language-model-only regex
  target, `merge_expert_lora_on_save` replaced by the dense `merge` path) **versus FullFT on `B200:4`** (and the
  `H200:8` fallback the report projects) — record per-step peak VRAM, per-step wall clock, and whether the save loads.
- **`MT5.4` — vLLM reload parity** on the smoke checkpoint (`verify_muse_automodel_reload`, and `--enable-lora` serving
  of the adapter) plus the exact `MG6` cost projection.
- **Outputs:** `gate_evidence/MG5/smoke_report.json`, `gate_evidence/MG5/dense_parallelism_feasibility.json`,
  `gate_evidence/MG5/halo_sdpo_cpu_tests.json`, `gate_evidence/MG5/mg6_cost_lock.json`.
- **✋ STOP at `MG5 = PENDING_HUMAN_REVIEW` and await `"PASS MG5 — proceed to MG6 (budget approved)"`.**

---

## Stage `MG6` — Direct Anchored SDPO & Controlled Gemma-4-Equivalent Optimization Pressure

- **Gate ID:** `MG6` | **Status:** `LOCKED` | **Paid GPU:** Yes (`H200:4`, budget locked at `MG5`) | **Depends On:** `MG5`
- **`MT6.1` — Direct Anchored SDPO (`mg_sdpo_direct_wc_spark`), no GRPO round first:** take `G=8` base rollouts of the
  `MG4`-locked arm, add a White Circle **Multi-Set** feedback block and a `muse-spark-1.3` **critique** plus a
  **verified peer** answer, and distil directly onto the pinned base with `sft_loss_weight: 0.0`,
  `sdpg_teacher_source: reference`, JSD + anchored `reverse_kl`, `rollout_reasoning_end_token: "<|eom|>"`.
  Anchoring is the point: the Dense arm starts from a weaker base than the MoE arm, so an unanchored distil would
  measure the teacher, not the policy.
- **`MT6.2` — Controlled Gemma-4-equivalent optimization pressure:** the `FG6`-matched ladder
  `mg_grpo_r1` → `mg_grpo_r2` [→ `mg_grpo_r3`], then `mg_vanilla_sdpg`, `mg_wc_multiset_unanchored`,
  `mg_wc_multiset_anchored`, `mg_wc_spark_anchored`. Same `184` train prompts, same `G=8` (+ hard-prompt top-up to
  `G=16`), same TI-2 four-rung reward, same rounds/LR/KL ladder as `FG6`, so the Dense-vs-MoE difference is the model.
  Every arm logs `kl`, `kl_loss`, `positive_kl_mean`, `negative_kl_mean`, `reference_kl`, `opd_loss`, `sft_loss`,
  `grad_norm`, `learning_rate`, `epoch`, `step` at every step.
- **`MT6.3` — 10-family `val`-only selection (`data/final/val.jsonl`, `129` samples) plus `AutoModel` reload check**
  (`verify_muse_automodel_reload`, `is_lora` which way the winner was trained). `heldout` stays sealed.
- **Outputs:** `gate_evidence/MG6/kl_trajectories.json`, `gate_evidence/MG6/val_checkpoint_leaderboard.json`,
  `gate_evidence/MG6/selected_checkpoint.json`, `gate_evidence/MG6/qualitative_diff_audit.md`,
  `gate_evidence/MG6/automodel_reload_receipt.json`.
- **✋ STOP at `MG6 = PENDING_HUMAN_REVIEW` and await `"PASS MG6 — proceed to MG7"`.**

---

## Stage `MG7` — Untouched 18-Family Real-World Held-Out 3-Seed Evaluation & KL-Dynamics Report

- **Gate ID:** `MG7` | **Status:** `LOCKED` | **Paid GPU:** Yes (`1× H200`, `~$1–$3`) | **Depends On:** `MG6` |
  **Conditional Pass:** NOT ALLOWED
- **`MT7.1` — Official 3-seed evaluation on untouched `data/final/heldout.jsonl` (`48 × 3 = 144` samples)** of the
  pre-locked `MG6` winner against the frozen `MG4` base dictionary. Aggregates only.
- **`MT7.2` — Dense vs MoE KL dynamics comparison report:** the `MG6` per-step KL trajectory of the Dense arm beside the
  `FG6` MoE arm's, at matched rounds and LR, with the `MG7` held-out lift and functional delta beside it.
- **`MT7.3` — Clean-environment judge reproducibility smoke:**
  `scripts/judge_eval_solbaxbench.py --report_to=none`, zero secrets, offline Foundry only.
- **Outputs:** `eval_results/meta/trained/heldout_3seed_summary.json`,
  `gate_evidence/MG7/final_comparison_report.json`, `gate_evidence/MG7/kl_dynamics_comparison.json`,
  `gate_evidence/MG7/repro_smoke_report.json`.
- **✋ STOP at `MG7 = PENDING_HUMAN_REVIEW` and await `"PASS MG7 — proceed to MG8"`.**

---

## Stage `MG8` — Public Release, `ft-meta` Submission Manifest & Authorized Push

- **Gate ID:** `MG8` | **Status:** `LOCKED` | **Paid GPU:** None | **Depends On:** `MG7` | **Conditional Pass:** NOT ALLOWED
- **`MT8.1`:** Publish the public HF model (winning `Muse-Glimmer-30B` checkpoint or adapter) with a Halo Competition
  model card.
- **`MT8.2`:** Full secret scan (`0` hits) and file-size audit (`< 10 MB`/file, `< 100 MB` diff).
- **`MT8.3`:** Populate & schema-validate `competition/submission.yaml` (`track: ft-meta`) and
  `competition/SUBMISSION.md`.
- **`MT8.4`:** Push the final `ft-meta` branch to the `public` fork **only** after an explicit `"PASS MG8"` human
  approval before the Dec 13 cutoff.
- **Outputs:** `gate_evidence/MG8/hf_release_manifest.json`, `gate_evidence/MG8/security_scan_report.json`,
  `gate_evidence/MG8/manifest_validation.json`, `gate_evidence/MG8/push_receipt.json`.
- **✋ STOP: `T8.5`-equivalent receipt (`gate_evidence/MG8/push_receipt.json`) follows the authorized push, not before.**
