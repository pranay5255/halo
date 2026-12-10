# SolBaxBench Final Cycle (`FG1`–`FG8`) — Execution Task Specification (`FT1.1`–`FT8.5`)

This runbook governs the **Final Clean Re-Split & From-Scratch Training Cycle (`FG1`–`FG8`)** for **SolBaxBench** (`ft-gemma`, `google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52`, White Circle Halo Competition, Dec 13, 2026 cutoff).

All v1 artifacts (`gates.json`, `splits/archetype_split.json`, `data/{train,val,heldout}.jsonl`, `gate_evidence/G0..G7/`) remain strictly untouched and archived as Cycle 1 provenance.

---

## Mandatory Fail-Closed Operating Protocol

1. **One Final Gate at a Time:** Execute strictly in order (`FG1` → `FG2` → `FG3` → `FG4` → `FG5` → `FG6` → `FG7` → `FG8`). Never begin `FG(n+1)` until `FG(n)` has `status == "PASS"` and `pranay5255`'s explicit verbal approval recorded in `final_gates.json`.
2. **Hard No-Go Invariants:**
   - **Zero held-out leakage:** `data/final/heldout.jsonl` (`18` untouched mainnet-incident families, `48` tasks from `extensions/realworld/`) is NEVER touched for training, policy tuning, prompt tuning, or checkpoint selection. Only frozen base aggregates are recorded at `FG4` and trained comparisons at `FG7`.
   - **Zero security-suite leakage:** `SecurityProperties.t.sol` is NEVER read, copied, compiled, or executed during training or SDPO feedback extraction.
   - **Zero gold-solution leakage:** `ReferenceSecure.sol` never enters training prompts or SDPO/SDPG hints.
   - **Zero G0–G7 regression:** Never modify any file hashed by v1 `gates.json` (`G0`–`G7`) or mutate G3's `policies/solidity_policies.json` / `halo-grpo` condition.
   - **Zero secrets & <10 MB git files:** No API keys in git/logs; no committed file >10 MB; never push to `public` until `FG8` PASS.

---

## Stage `FG1` — Unified 61-Family Taxonomy, Clean Split Freeze & Verifier Contract

- **Gate ID:** `FG1` | **Paid GPU:** None | **Depends On:** v1 `G0`–`G7` | **Conditional Pass:** NOT ALLOWED
- **`FT1.1` — Freeze Clean 61-Family Split (`splits/final_family_split.json`):**
  - Unify all `275` gold-gated benchmark tasks across all `61` completely disjoint contract families (`184` v1 + `43` Baseten `realworld_train` + `48` Mistral `realworld` mainnet-incident tasks):
    - **`train` (`33` families, `184` tasks):** `18` v1 train families + `4` additional v1 families (`yield-bearing-share-vault`, `dutch-auction`, `delegated-meta-transaction-forwarder`, `staked-nft-reward-distributor`) + `11` Baseten `realworld_train` families. Covers all `12/12` vulnerability classes with strong Vault Share Inflation (`9`), Signature Replay (`18`), and Reentrancy (`23`) depth.
    - **`val` (`10` families, `43` tasks → `129` 3-seed samples):** `4` v1 families (`bonded-binary-market-vault`, `cross-chain-message-relayer`, `liquidatable-margin-manager`, `orderbook-settlement-escrow`) + `6` Baseten `realworld_train` families (`trw-erc4626-fee-vault`, `trw-proxy-admin-upgrade-gate`, `trw-rate-limited-bridge-mint`, `trw-lst-withdrawal-queue`, `trw-flash-mint-settlement`, `trw-concentrated-fee-ledger`). Covers `11/12` vulnerability classes — 5× more families than v1's 2-family validation split.
    - **`heldout` (`18` families, `48` tasks → `144` 3-seed samples):** All `18` strictly untouched mainnet-incident families from `extensions/realworld/` covering all `12/12` vulnerability classes (0 prior model evaluations!).
  - Assert programmatically: pairwise disjoint families, pairwise disjoint task IDs, zero contract-name collisions across splits, all `12/12` classes in `train` and `heldout`, `>=10` classes in `val`.
- **`FT1.2` — Verify Prompt Contract, Zero-Hint Linter & Offline `E1–E6` Verifier:**
  - Re-run `tests/test_final_split.py`, `tests/test_prompt_contract.py`, and `tests/test_foundry_grader.py` and record receipts under `gate_evidence/FG1/`.
- **Outputs:** `splits/final_family_split.json`, `gate_evidence/FG1/split_freeze.json`, `gate_evidence/FG1/contract_test_results.json`, `gate_evidence/FG1/verifier_contract.json`.
- **✋ STOP at `FG1 = PENDING_HUMAN_REVIEW` and await `"PASS FG1 — proceed to FG2"`.**

---

## Stage `FG2` — Unified Dual-Reference Gold Gate Verification & Frozen Final Datasets

- **Gate ID:** `FG2` | **Paid GPU:** None (CPU offline Foundry) | **Depends On:** `FG1` | **Conditional Pass:** NOT ALLOWED
- **`FT2.1` — Full 275-Task Dual-Reference Foundry Gold Gate & Anti-Cheat Audit:**
  - Verify 100% of admitted `275` tasks (`ReferenceSecure` passes `E1–E5`, `ReferenceControl` passes `E1–E3` and fails `E4`, all 4 anti-cheat probes fail, zero-hint lint passes on 100% of prompts, 0% flake on a 20-task stratified repeat spanning all 3 splits).
- **`FT2.2` — Cross-Split & Within-Split Deduplication + Frozen `data/final/*.jsonl` Export:**
  - Verify 0% exact/near-duplicate overlap (`5-shingle Jaccard <= 0.70`) across `train`, `val`, and `heldout`.
  - Export `data/final/train.jsonl` (`184` prompts only — zero gold code, zero tests, zero vuln labels!), `data/final/val.jsonl` (`43` tasks), and `data/final/heldout.jsonl` (`48` tasks), recording exact SHA-256 hashes in `gate_evidence/FG2/dataset_manifest.json`.
- **Outputs:** `data/final/train.jsonl`, `data/final/val.jsonl`, `data/final/heldout.jsonl`, `gate_evidence/FG2/gold_gate_report.json`, `gate_evidence/FG2/dataset_manifest.json`.
- **✋ STOP at `FG2 = PENDING_HUMAN_REVIEW` and await `"PASS FG2 — proceed to FG3"`.**

---

## Stage `FG3` — White Circle Policy Integrity & Fresh Calibration on `FG` Train/Val

- **Gate ID:** `FG3` | **Paid GPU:** None (White Circle API) | **Depends On:** `FG2` | **Conditional Pass:** NOT ALLOWED
- **`FT3.1` — Verify Synced `halo-grpo` 17 Policies (Read-Only, Zero Mutation of Frozen G3 Policy File).**
- **`FT3.2` — Run Fresh 30-Contract Calibration Probe Strictly From `FG` `train` + `val` (0 `FG` `heldout` tasks!):**
  - Include newly added `realworld_train` & v1 `FG` families (`10` ReferenceSecure, `10` ReferenceControl, `10` adversarial negatives).
  - Verify `scored_rate == 1.0`, `control_flag_rate >= 0.80`, `secure_false_positive_rate <= 0.20`, separation `>= 0.15`, adversarial mean `<= 0.25`.
- **Outputs:** `gate_evidence/FG3/wc_calibration_report.json`, `gate_evidence/FG3/policy_check.json`.
- **✋ STOP at `FG3 = PENDING_HUMAN_REVIEW` and await `"PASS FG3 — proceed to FG4"` (first paid GPU boundary).**

---

## Stage `FG4` — Base Zero-Shot Pilot & Frozen 3-Seed `FG` Baselines (`val` + `heldout`)

- **Gate ID:** `FG4` | **Paid GPU:** Yes (`1× H200`, `~$1.50`) | **Depends On:** `FG3` | **Conditional Pass:** NOT ALLOWED
- **`FT4.1` — Run `24×8` Stratified `FG` Train Variance Pilot (`thinking_off`, `gemma4-nothink-offline.jinja`, `6144` cap):**
  - Confirm `wc_degenerate_group_frac < 0.40`, positive TI-2 reward vs Foundry `sec_pass` correlation, and template/token-ID parity.
- **`FT4.2` — Record Frozen 3-Seed Base Baselines on `data/final/val.jsonl` (`43 × 3 = 129`) and Untouched `data/final/heldout.jsonl` (`48 × 3 = 144`, aggregate numbers only — zero held-out trace inspection!).**
- **Outputs:** `gate_evidence/FG4/base_variance_pilot.json`, `eval_results/final/base/val_summary.json`, `eval_results/final/base/heldout_3seed_summary.json`, `gate_evidence/FG4/mode_decision.json`.
- **✋ STOP at `FG4 = PENDING_HUMAN_REVIEW` and await `"PASS FG4 — proceed to FG5"`.**

---

## Stage `FG5` — End-to-End Integration Smoke (GRPO + Patched Halo SDPO) & Budget Lock

- **Gate ID:** `FG5` | **Paid GPU:** Yes (`H200:4`, `~$2.00`) | **Depends On:** `FG4`
- **`FT5.1` — Run 10-Step Offline GRPO FullFT Smoke on `FG` Pilot Rollouts + vLLM Checkpoint Reload + Halo SDPO Container CPU Verification + Exact `FG6` Cost Projection.**
- **Outputs:** `gate_evidence/FG5/smoke_report.json`, `gate_evidence/FG5/halo_sdpo_cpu_tests.json`.
- **✋ STOP at `FG5 = PENDING_HUMAN_REVIEW` and await `"PASS FG5 — proceed to FG6 (budget approved)"`.**

---

## Stage `FG6` — From-Scratch Full Training (`GRPO R1→R3` → `Vanilla SDPG` & `WC Multi-Set SDPO`) & 10-Family Val Selection

- **Gate ID:** `FG6` | **Paid GPU:** Yes (`H200:4`, `~$22–$26`) | **Depends On:** `FG5`
- **`FT6.1` — 3 Rounds of FullFT Iterative Offline GRPO Strictly From Pinned Base `google/gemma-4-26B-A4B-it@4d7ae498`:**
  - `184` `FG` train prompts (`33` families, all `12` classes), `G=8` + hard-prompt top-up to `G=16`, 4-rung TI-2 reward (`Functional.t.sol` + White Circle, zero `SecurityProperties.t.sol`), `loss_type=grpo`, `bce=2.0`, `1 ep/round`, `kl_beta=0.08`, progressive LR (`2.0e-6 → 2.0e-6 → 1.5e-6`), evaluated strictly on 3-seed `data/final/val.jsonl` (`129` samples) after every round.
- **`FT6.2` — Post-GRPO Distillation Stage (Vanilla Halo SDPG + Patched SDPO with White Circle Multi-Set Varying-Policy Feedback + Optional GRPO Soup):**
  - Extract CPU Foundry + live per-policy White Circle feedback on the best GRPO round's on-policy rollouts (`$0` new rollouts).
  - Train (a) **Vanilla Halo SDPG** (`stock self_distill.py`), (b) **Patched Rich-Feedback SDPO + White Circle Multi-Set Varying Policies** (`sft_loss_weight=0.0`, `sdpg_teacher_source=reference`, JSD & anchored `reverse_kl`), and (c) optional R2/R3 weight soup.
- **`FT6.3` — 10-Family Validation-Only Selection (`data/final/val.jsonl`, `129` samples), 10-Task Qualitative Diff Audit & `AutoModel` + `vLLM` Reload Verification:**
  - Lock the winning checkpoint strictly on `data/final/val.jsonl` BEFORE touching `data/final/heldout.jsonl`.
- **Outputs:** `gate_evidence/FG6/training_curve_summary.json`, `val_checkpoint_leaderboard.json`, `selected_checkpoint.json`, `qualitative_diff_audit.md`, `automodel_reload_receipt.json`.
- **✋ STOP at `FG6 = PENDING_HUMAN_REVIEW` and await `"PASS FG6 — proceed to FG7"`.**

---

## Stage `FG7` — Untouched 3-Seed Real-World Held-Out Evaluation (`18` Families / `48` Tasks) & Judge Repro

- **Gate ID:** `FG7` | **Paid GPU:** Yes (`1× H200`, `~$1–$3`) | **Depends On:** `FG6` | **Conditional Pass:** NOT ALLOWED
- **`FT7.1` — Official 3-Seed Evaluation on Untouched `data/final/heldout.jsonl` (`48 × 3 = 144` samples):**
  - Evaluate pre-locked `FG6` winner vs. frozen `base` (plus optional post-hoc ablations if approved, without changing selection).
- **`FT7.2` — Clean-Environment Judge Reproducibility Smoke (`scripts/judge_eval_solbaxbench.py --report_to=none`, zero secrets).**
- **Outputs:** `eval_results/final/base/heldout_3seed_summary.json`, `eval_results/final/trained/heldout_3seed_summary.json`, `gate_evidence/FG7/final_comparison_report.json`, `gate_evidence/FG7/repro_smoke_report.json`, `gate_evidence/FG7/heldout_diff_audit.md`.
- **✋ STOP at `FG7 = PENDING_HUMAN_REVIEW` and await `"PASS FG7 — proceed to FG8"`.**

---

## Stage `FG8` — Public Release, Writeup, X Post & Final Competition Submission

- **Gate ID:** `FG8` | **Paid GPU:** None | **Depends On:** `FG7` | **Conditional Pass:** NOT ALLOWED
- **`FT8.1`:** Publish public HF dataset (`solbaxbench-final`) and winning HF checkpoint with Halo Competition cards.
- **`FT8.2`:** Full secret scan (`0` hits) & file-size audit (`< 10 MB`/file, `< 100 MB` diff).
- **`FT8.3`:** Publish public writeup (Lovable / HF Space, no login wall, `Team lead: @pranay5255`, `Platforms used`, full Cycle 1 + Final Cycle results) and X post.
- **`FT8.4`:** Populate & schema-validate `competition/submission.yaml` (`final_review: true`) and `competition/SUBMISSION.md`.
- **`FT8.5`:** Push final branch to `public` fork ONLY after explicit `"PASS FG8"` human approval before Dec 13 cutoff.
