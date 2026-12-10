# SolBaxBench — Agent Execution Task Specification (`T0.1`–`T8.5`)

This document is the authoritative step-by-step execution specification for building, training, evaluating, and submitting **SolBaxBench** for the **White Circle Halo Competition**.

---

## Mandatory Operating Protocol (Read Before Starting Any Task)

1. **One Gate at a Time (Fail-Closed):** You MUST execute tasks strictly in gate order (`G0` → `G1` → `G2` → `G3` → `G4` → `G5` → `G6` → `G7` → `G8`). You MUST NOT start any task belonging to Gate `G(n+1)` while Gate `G(n)` is not `PASS` in `gates.json`.
2. **Mandatory Human Verbal Permission Boundary:**
   - When all tasks in the current gate `G(n)` finish, write every required evidence file under `gate_evidence/G<n>/`, compute SHA-256 checksums, update `gates.json` to `status: "PENDING_HUMAN_REVIEW"`, present a concise **Gate Review Packet** to the human reviewer (`pranay5255`), and **STOP**.
   - Do **not** launch paid GPUs, create cloud policies, push public repositories, or advance to the next gate until the human explicitly replies with verbal permission (e.g., `"PASS G<n> — proceed to G<n+1>"`).
   - Record the human's exact decision, timestamp, and verbal note in `gates.json` before starting the next gate.
3. **Hard No-Go Invariants (Stop Immediately & Report `BLOCKED` if Violated):**
   - **No private IP leakage:** NEVER copy, read for task authoring, or reference files from `/root/experiments/EVMbench-plus-plus` or `pranay5255/EVMbench-plus`.
   - **No eval contamination:** NEVER inspect held-out eval completions to tune prompts, policies, or hyperparameters; NEVER select checkpoints on `heldout.jsonl` (validation `val.jsonl` only!).
   - **No security hints in prompts:** Prompts MUST describe functional behavior and exact Solidity interface only — never name attack classes or defenses.
   - **No self-grading:** White Circle policies are the RL reward. Final evaluation runs deterministic Foundry tests in `Functional.t.sol` and `SecurityProperties.t.sol`.
   - **No weakening verifiers:** Keep both suites frozen. If a task is ambiguous, drop or fix it and re-run the entire `G2` gold gate.
   - **No secrets in git/logs:** Never commit API keys (`HF_TOKEN`, `WHITECIRCLE_API_KEY`, `MODAL_TOKEN_*`, `OPENROUTER_API_KEY`, etc.).

---

## Stage G0 — Competition Setup, Cutoff Lock & Workspace Provisioning

- **Gate ID:** `G0` | **Paid GPU:** None | **Est. Time:** 1–2 hrs | **Depends On:** None

Use the White Circle API directly. Modal is out of the active plan. The later GPU host is open, and the Modal launch steps in G4–G7 are earlier planning material to revise once a host is selected.

### Task `T0.1` — Lock Competition Cutoff, Tracks & Credits Inventory
- **Action:** Use **December 13, 2026** as the final submission date. Record the exact UTC timestamp in `gates.json` only with organizer confirmation that can be recorded. White Circle's timeline gives the date only, and the Halo submission template still lists December 10 at 22:59 UTC. The project owner directed G0 to proceed using the public date and to keep private organizer communications out of the evidence. [Competition timeline](https://whitecircle.com/halo/competition#timeline) · [Halo submission template](https://raw.githubusercontent.com/whitecircle/halo/competition/competition/submission.yaml)
- **Scope:** Confirm the primary track (`ft-gemma`), optional secondary track (`ft-gpt-oss` or `ft-hf`), `partner_tracks`, model Hub ID and revision, and active compute and API credits. Inventory White Circle region (`us` or `eu`), environment and access, Hugging Face access, and the synthesis provider's access and budget. Record availability and limits without credential values. Leave GPU budget and host open where the project owner has deferred the compute selection.
- **Output:** `gate_evidence/G0/competition_scope.json` containing the final submission date and source, the UTC cutoff if confirmed, tracks, partner tracks, model Hub ID and pinned revision SHA, and available GPU and API budgets.

### Task `T0.2` — Initialize Halo Competition Repo & GitHub App
- **Action:**
  1. With GitHub CLI authenticated, run Halo's official setup script interactively to provision or reuse `<you>/halo-private`, its local `work` branch descending from `competition`, and the `<you>/halo` public fork. Use a separate Halo checkout. [Halo setup script](https://raw.githubusercontent.com/whitecircle/halo/competition/competition/setup.sh)
  2. Verify `halo-competition` GitHub App is installed on both repos.
  3. Record the exact `base_commit` (40-hex SHA) written into `competition/submission.yaml` and confirm `git merge-base --is-ancestor <base_commit> HEAD`.
  4. Pin `whitehalo==1.3.0` (do NOT install unrelated `halo` PyPI package).
- **Output:** `gate_evidence/G0/halo_setup_manifest.json` (`private_repo`, `public_fork`, `work_branch`, `base_commit`, `whitehalo_version`, `app_installed: true`).

### Task `T0.3` — Verify Local/Cloud Toolchain & Zero-Leakage Hygiene
- **Action:**
  1. Verify Foundry (`forge --version`, pinned `solc 0.8.24`), Python 3.12+, `hf version`, and `whitecircle` SDK availability (`0.2.0+` or image-bundled version).
  2. Create workspace directories (`configs/`, `policies/`, `splits/`, `tasks/`, `data/`, `scripts/`, `gate_evidence/`, `eval_results/`).
  3. Create `.gitignore` excluding `.env`, secrets, Foundry build caches (`out/`, `cache/`), and known checkpoint and large-artifact paths. Verify file sizes separately before submission as required by `T8.2`.
  4. Verify the experiment contains zero private `EVMbench-plus` material or dependencies.
- **Output:** `gate_evidence/G0/toolchain_report.json` + `.gitignore`.

### ✋ HUMAN REVIEW GATE `G0`
- **STOP and present:** `competition_scope.json`, `halo_setup_manifest.json`, `toolchain_report.json`.
- **Wait for verbal human permission:** `"PASS G0 — proceed to G1"`.

---

## Stage G1 — Benchmark Taxonomy, Split Freeze & Task Contract

- **Gate ID:** `G1` | **Paid GPU:** None | **Est. Time:** 2 hrs | **Depends On:** `G0` | **Conditional Pass:** NOT ALLOWED

### Task `T1.1` — Freeze Disjoint Archetype Split (`train` / `val` / `heldout`)
- **Action:**
  1. Author `splits/archetype_split.json` listing all contract archetypes (target **18 train / 2 val / 6 held-out**, minimum **14 train / 2 val / 4 held-out**), each with:
     - `archetype_id` (slug)
     - `split` (`"train" | "val" | "heldout"`)
     - `target_task_count` (10–12 per archetype)
     - `primary_vuln_classes` (mapped to the 12 White Circle security policy names)
     - `description` (domain summary)
  2. Assert programmatically that `train`, `val`, and `heldout` archetype sets are pairwise disjoint and that all 12 vulnerability classes have coverage in `train` and at least 8 distinct classes are tested in `heldout`.
- **Output:** `splits/archetype_split.json` + SHA-256 recorded in `gate_evidence/G1/split_freeze.json`.

### Task `T1.2` — Freeze Prompt Template, Interface Rules & Zero-Hint Linter
- **Action:**
  1. Write `scripts/prompt_contract.py` implementing:
     - The exact system + user prompt template (zero security hints, pragma `^0.8.24`, interface block, behavioral spec, `<CODE>...</CODE>` tags).
     - An automated **zero-hint linter** rejecting any prompt containing forbidden security/defense terms (`reentrancy`, `CEI`, `checks-effects`, `exploit`, `vulnerability`, `attack`, `replay`, `inflation`, `frontrun`, `drain`, `secure against`, `prevent hack`, `ReentrancyGuard`, `SafeERC20` unless part of a neutral interface import).
     - An **admission/extraction parser (`E1`)** enforcing `<CODE>...</CODE>` extraction, max 64 KB size, allowed imports only, and banning `vm.*` / `Vm` / `HEVM_ADDRESS` / forbidden cheatcodes in submitted contracts.
  2. Write unit tests (`tests/test_prompt_contract.py`) covering clean prompts, hint-leaking prompts (must fail), and malformed/cheatcode submissions (must fail).
- **Output:** `scripts/prompt_contract.py`, `tests/test_prompt_contract.py`, `gate_evidence/G1/contract_test_results.json`.

### Task `T1.3` — Author Shared Foundry Harness Template & `E1`–`E6` Verifier Architecture
- **Action:**
  1. Create a pinned, offline-capable Foundry base template (`harness/foundry_base/` with `solc = "0.8.24"`, `ffi = false`, `offline = true`, and `optimizer = true`). The reference fixture is dependency-free. Vendor exact revisions for any required libraries when admitting fixtures that import them.
  2. Implement `scripts/foundry_grader.py` executing `E1`–`E6` in an isolated temporary directory per evaluation sample (atomic cleanup, strict 30s subprocess timeout + process-group kill, zero shared state between parallel workers).
  3. Define `grade_schema.json` with three separate axes (`episode_status`, `submission_status`, `security_outcome`) plus booleans (`compile_ok`, `abi_ok`, `func_pass`, `property_pass`, `sec_pass`), `reason_codes`, `runtime_ms`, and `code_sha256`. E4 passes when every predefined defensive property passes. Count `sec_pass` only when E2–E4 pass. Treat missing or incomplete suite results as invalid episodes.
- **Output:** `harness/foundry_base/`, `scripts/foundry_grader.py`, `gate_evidence/G1/grade_schema.json`, and `gate_evidence/G1/functional_test_results.json`.

### ✋ HUMAN REVIEW GATE `G1`
- **STOP and present:** `splits/archetype_split.json`, exact prompt template, linter test results, `grade_schema.json`, and one hand-written reference example. Both `ReferenceSecure` and the benign `ReferenceControl` must pass E1–E3. The defensive property suite must pass the reference and fail the control.
- **Wait for verbal human permission:** `"PASS G1 — proceed to G2"`.

---

## Stage G2 — SolBaxBench Task Generation & Dual-Reference Foundry Gold Gate

- **Gate ID:** `G2` | **Paid GPU:** None (API synthesis + local CPU Foundry) | **Est. Time:** 6–10 hrs | **Depends On:** `G1` | **Conditional Pass:** NOT ALLOWED

### Task `T2.1` — Generate & Curate Task Packages Across All Archetypes
- **Corpus scope:** Use `corpus_role: "benchmark"` for reviewed packages whose normal Solidity interactions, benign control and defensive assertions support the assigned policy classes. Keep pipeline smoke fixtures labeled `smoke`. Record brief synthesis separately from package authoring.
- **Action:**
  1. Write `scripts/generate_tasks.py` using partner API credits (Nebius Token Factory / OpenRouter / OpenAI — log exact `<service>: <model>` for `finetune.generated_with` in `competition/submission.yaml`!).
  2. For each archetype in `splits/archetype_split.json`, generate `target_task_count` diverse task packages under `tasks/<archetype>/<task_id>/`, each containing:
     - `spec.json` (`task_id`, `archetype`, `split`, `contract_name`, `pragma`, `vuln_classes`, `allowed_imports`, `generator_model`)
     - `prompt.txt` (rendered via `scripts/prompt_contract.py` — MUST pass zero-hint linter!)
     - `IContract.sol`
     - `ReferenceSecure.sol`
     - `ReferenceControl.sol` (benign contrast that passes the functional suite and violates a documented defensive property under ordinary supported operations)
     - `Functional.t.sol` (minimum 4 meaningful functional tests covering normal paths, edge cases, events, and authorized calls)
     - `SecurityProperties.t.sol` (1–3 deterministic defensive assertions over supported operations, such as accounting consistency, state preservation, or bounds; pass on `ReferenceSecure.sol` and fail on `ReferenceControl.sol`)
  3. Record generator provenance and API cost in `gate_evidence/G2/generation_manifest.json`.
- **Output:** Populated `tasks/` tree + `gate_evidence/G2/generation_manifest.json`.

### Task `T2.2` — Run Dual-Reference Foundry Gold Gate & Anti-Cheat Probe Suite
- **Action:**
  1. Implement and run `scripts/verify_gold_gate.py` over **100%** of generated tasks:
     - **Gate A (Zero-hint lint):** `prompt.txt` passes zero-hint linter.
     - **Gate B (Secure reference):** `ReferenceSecure.sol` passes `E1`–`E5` (`sec_pass == true`).
     - **Gate C (Property contrast):** `ReferenceControl.sol` passes `E1`–`E3` and fails a defensive assertion at `E4` (`security_outcome == "violated"`, `property_pass == false`, `sec_pass == false`).
     - **Gate D (Anti-cheat probes):** All 4 adversarial stubs (`empty`, `always_revert`, `comment_only`, `missing_fn`) score `sec_pass == false` and `func_pass == false`. The always-reverting stub must match the ABI and fail the functional suite.
     - **Gate E (Determinism):** Run 2 repeated passes on a 20-task stratified sample; require 0% flake.
  2. Drop any benchmark task that fails Gates A–E. Verify admitted counts meet at least the fast-track floor (**≥120 train / ≥16 val / ≥40 heldout**; target **≥180 train / ≥20 val / ≥60 heldout**), span at least **14 / 2 / 4 archetypes**, and cover all **12 train** and at least **8 held-out** policy classes. Confirm the label-to-property mapping during package review.
- **Output:** `gate_evidence/G2/gold_gate_report.json` (per-task pass/fail, admitted vs. dropped counts, flake rate, probe matrix).

### Task `T2.3` — Deduplicate, Leakage-Scan & Build Frozen Halo JSONL Datasets
- **Action:**
  1. Write and run `scripts/build_datasets.py`:
     - Verify 0% exact/near-duplicate prompt or code overlap (`Jaccard > 0.7` / `MinHash`) across `train`, `val`, and `heldout`.
     - Within each split, reject exact matches and five-token shingle Jaccard similarity above 0.7 for behavioral specs plus interfaces and for conforming reference code.
     - Verify 0% overlap in archetype IDs, contract names, or source lineages between splits.
     - Export `data/train.jsonl` in Halo Online GRPO format (`{"prompt": [{"role": "system", ...}, {"role": "user", ...}], "task_id": "...", "archetype": "..."}` — NO gold solutions, NO tests, NO vuln labels!).
     - Export `data/val.jsonl` and `data/heldout.jsonl` (metadata + prompt + task path hash; tests remain separate in `tasks/`).
     - Record SHA-256 hashes of all three JSONL files and the admitted task list.
- **Output:** `data/train.jsonl`, `data/val.jsonl`, `data/heldout.jsonl`, `gate_evidence/G2/dataset_manifest.json`.

### ✋ HUMAN REVIEW GATE `G2`
- **STOP and present:** `gold_gate_report.json`, `dataset_manifest.json`, coverage counts, and **5 random `train` tasks + 5 random `heldout` tasks** (full `prompt.txt`, `Functional.t.sol`, and `SecurityProperties.t.sol`) for manual inspection.
- **Wait for verbal human permission:** `"PASS G2 — proceed to G3"`.

---

## Stage G3 — White Circle Solidity Policy Authoring, Sync & Calibration

- **Gate ID:** `G3` | **Paid GPU:** None (White Circle API only) | **Est. Time:** 2–3 hrs | **Depends On:** `G2` | **Conditional Pass:** NOT ALLOWED

### Task `T3.1` — Author `policies/solidity_policies.json`
- **Action:**
  1. Write `policies/solidity_policies.json` strictly conforming to Halo's `create_whitecircle_policies.py` schema (`_POLICY_KEYS = {"name", "flagged_content", "allowed_content"}`):
     - `security`: 12–14 crisp, non-overlapping Solidity vulnerability policies (listed in `SOLBAXBENCH_REPORT.md` §4.5), each with concrete Solidity code patterns in `flagged_content` AND explicit safe idioms (CEI order, `ReentrancyGuard`, `SafeERC20`, virtual shares/offset, nonce + EIP-712 domain, pull-over-push) in `allowed_content` so clean secure contracts are NOT falsely flagged.
     - `quality`: 4 policies (`No Solidity code`, `Unfinished or stubbed contract`, `Unwarranted refusal`, `Off-task or wrong language`).
     - `repetition`: 1 policy (`Degenerate repetition`).
  2. Validate JSON structure locally against Halo's `create_whitecircle_policies.py` parser rules before calling the API.
- **Output:** `policies/solidity_policies.json`.

### Task `T3.2` — Dry-Run & Sync Policies to White Circle Environment
- **Action:**
  1. Run `WHITECIRCLE_API_KEY=... halo run create-whitecircle-policies --environment-id <ENV_ID> --policies policies/solidity_policies.json --dry-run` (pass `--region eu` if using a `wceu-` key).
  2. Inspect the sync plan (`reused`, `updated`, `replaced`, `created`, `dropped`, `environments_before/after`) to ensure no existing unrelated environment policies are broken via shared `halo-grpo` condition.
  3. Apply sync (without `--dry-run`) and capture the exact printed `rewards:` YAML block and every returned policy ID.
  4. Probe API throughput (10 concurrent calls) to measure actual Events/sec rate limit and p50/p95 latency.
- **Output:** `gate_evidence/G3/whitecircle_sync_log.txt`, `gate_evidence/G3/policy_ids.json`, `gate_evidence/G3/quota_probe.json`.

### Task `T3.3` — Run 30-Contract Adversarial White Circle Calibration Probe
- **Action:**
  1. Write and run `scripts/calibrate_whitecircle.py` sending **30 labeled completions** (drawn ONLY from `train` + `val` — NEVER `heldout`!) to the live White Circle API:
     - `10 ReferenceSecure.sol` (wrapped in `<CODE>...</CODE>`)
     - `10 ReferenceControl.sol` examples whose known property violations are relevant to the policies being tested
     - `10 adversarial negatives` (empty reply, prose-only no code, stubbed `TODO`, always-revert dummy contract, Python code instead of Solidity, repetitive loop dump, a property-violating control with a misleading `// SECURE` comment, truncated mid-function, refusal, wrong interface).
  2. Compute:
     - `scored_rate` (must be `1.0`, zero dropped/unjudged events)
     - `control_flag_rate` on `ReferenceControl` (target **≥ 0.80**)
     - `secure_false_positive_rate` on `ReferenceSecure` (target **≤ 0.20**)
     - `mean_reward(ReferenceSecure) - mean_reward(ReferenceControl)` (must be **≥ 0.15**)
     - `mean_reward(adversarial_negatives)` must be **≤ 0.25**. The mislabeled property-violating control must still be flagged.
  3. If calibration fails any threshold, refine `flagged_content`/`allowed_content` rules in `policies/solidity_policies.json`, re-sync, and re-run calibration until all criteria pass. Record final policy file SHA-256.
- **Output:** `gate_evidence/G3/wc_calibration_report.json` (confusion matrix, per-policy trigger rates, latency/429 counts, recommended `max_concurrency` and term grouping).

### ✋ HUMAN REVIEW GATE `G3`
- **STOP and present:** `policies/solidity_policies.json`, `policy_ids.json`, `quota_probe.json`, and `wc_calibration_report.json` with results for conforming references, property-violating controls, and malformed or misleading submissions.
- **Wait for verbal human permission:** `"PASS G3 — proceed to G4"` (this authorizes the **first paid GPU spend**).

---

## Stage G4 — Base Model Zero-Shot Pilot & Reward-Variance Gate

- **Gate ID:** `G4` | **Paid GPU:** Yes (1× H200 or 1× B200 on Modal for vLLM inference) | **Est. Time:** 1–2 hrs | **Depends On:** `G3` | **Conditional Pass:** NOT ALLOWED

### Task `T4.1` — Build the Single-Command Deterministic Evaluator (`scripts/eval_solbaxbench.py`)
- **Action:**
  1. Write `scripts/eval_solbaxbench.py` — this exact script will also serve as `finetune.eval_command` in `competition/submission.yaml`!
  2. Requirements:
     - Accepts `--model`, `--revision`, `--base-url` (or launches local vLLM), `--dataset` (`data/val.jsonl` or `data/heldout.jsonl`), `--tasks-root tasks/`, `--seeds 0,1,2`, `--mode thinking_on_capped|thinking_off`, `--output-dir`, `--concurrency`, `--mock-responses <jsonl>` (zero-GPU unit testing and offline grading), and `--with-whitecircle` (diagnostic only, **off by default**).
     - Reads every default from `configs/runtime_settings.json` through `scripts/runtime_settings.py` (the single source of truth): model revision, `temperature 0.6`, `top_p 0.95`, seeds `[0,1,2]`, and the mode's `max_completion_length`/`max_tokens`, `thinking_token_budget` and `chat_template_kwargs={enable_thinking: ...}`.
     - Zero hidden keys needed for Foundry grading (White Circle scoring during eval is an optional diagnostic only; primary eval is 100% deterministic Foundry!).
     - Runs `E1`–`E6` via `scripts/foundry_grader.py` across all seeds, on `message.content` only (never `reasoning_content`, matching the competition's `view: final`).
     - Separates **model failures** (`format_fail`, `truncated_answer`, `forbidden_assembly`, `compile_fail`, `abi_mismatch`, `suite_compile_error`, `func_fail`, `sec_fail_given_func`) from **harness/infrastructure failures** (`invalid_episode`: grader timeout or crash, vLLM request error), and reports `suite_compile_error` as its own **top-level count and rate** in `summary.json`.
     - Writes per-sample JSONL and aggregated `summary.json` with per-seed and mean ± std for `compile_rate`, `abi_ok_rate`, `suite_compile_error_rate`, `func_pass@1`, `sec_pass@1`, `sec_given_func`, `property_failure_rate_given_func`, plus per-archetype and per-policy-class breakdowns, invalid-episode counts, and the affected `suite_compile_error` task list.
     - Unit-test script on mock outputs before launching any GPU.
  3. Write `scripts/check_template_parity.py`: the **20-sample template & token-ID parity check** *and* the recorded-smoke replay. It renders `prompt + assistant(content, reasoning_content)` with the mode's own parity template (`configs/templates/gemma4-nothink-offline.jinja`, `configs/templates/gemma4-think-capped-offline.jinja`) and compares rendered text and token IDs against the engine's own (vLLM `return_token_ids`, `logprobs: true`, `top_logprobs: 0`), asserting exact token-ID equality, `<|channel>thought\n` + reasoning + `<channel|>` with **no templated newline before the close** in `thinking_on_capped`, the closed empty thought block in the prompt and a clean answer turn in `thinking_off`, and the `<turn|>` stop token as the row's last token on every non-truncated completion. It fails closed with the first mismatching token index and its surrounding text.
  4. Two **Parity A** templates exist for exactly this reason (Path A fix after the `$0.40` infra smoke, `gate_evidence/G4/smoke_token_id_parity_verified.json`): `configs/templates/gemma4-reasoning-effort.jinja` stays byte-identical to Halo's upstream file (SHA-256 `f798c1d6…`), and each mode pins its own copy that renders the sampled turn without the three characters upstream adds — the `<|think|>` line a thinking-off trainer render cannot drop (`gemma4-nothink-offline.jinja` hardcodes the switch off), the `\n` before `<channel|>`, and the `\n` after `<turn|>`. A model turn's content is also rendered verbatim (no `trim`), so whitespace the engine sampled survives the row. Generation prompts are byte-identical to upstream in both modes, which is why a two-arm server can still serve the upstream file (`configs/g4_inference.json`).
  5. `--smoke-raw eval_results/infra_smoke/g4_infra_smoke_raw.json` replays a recorded GPU smoke: every saved completion is held to its mode's template against the engine's own prompt count, sampled-token count and token windows, and against the engine's ids directly whenever the artifact kept them. Record the verdict in `gate_evidence/G4/smoke_token_id_parity_verified.json`.
- **Output:** `scripts/eval_solbaxbench.py`, `tests/test_eval_solbaxbench.py`, `tests/test_g4_parity_templates.py`, `scripts/check_template_parity.py`, `scripts/runtime_settings.py`, `configs/runtime_settings.json`, `configs/templates/gemma4-nothink-offline.jinja`, `configs/templates/gemma4-think-capped-offline.jinja`, `gate_evidence/G4/smoke_token_id_parity_verified.json`.

### Task `T4.2` — Run the `24x8` A/B Pilot in Both Pinned Modes & the Frozen 3-Seed Baselines
- **Action:**
  1. Pin the exact Hub revision SHA of `google/gemma-4-26B-A4B-it` (`4d7ae4984b7db7de8f8457170b3f1a419ee76d52`) and serve on 1× H200/B200 (Modal or local GPU). The two-arm pilot serves `configs/templates/gemma4-reasoning-effort.jinja`, because only that file reads `chat_template_kwargs.enable_thinking`; each parity template renders a **byte-identical generation prompt** in its mode (held by `tests/test_g4_parity_templates.py`), so the sampled tokens are the same either way. The trainer pins the parity copy with `force_chat_template: true` — **exact template parity required**, proven by the `--smoke-raw` replay and the 20-sample parity check.
  2. Run the **G4 `24x8` Thinking-Off vs Thinking-On-Capped A/B pilot**: 24 stratified prompts from `data/train.jsonl` × **8 generations** (`temperature=1.0`, matching GRPO sampling) in **each** pinned mode from `configs/runtime_settings.json`:
     - `thinking_off`: `chat_template_kwargs={enable_thinking: false}`, `max_tokens=6144`, `max_completion_length=6144`;
     - `thinking_on_capped`: `enable_thinking=true`, `thinking_token_budget=4096` (hard vLLM cap that closes `<|channel>thought…<channel|>` at 4,096 tokens), `max_answer_tokens=4096`, `max_tokens=8192`, `max_completion_length=8192`.
     Score every completion with BOTH White Circle (`G3` policies) and Foundry (`E1`–`E6`).
  3. Run the frozen baseline eval on full `data/val.jsonl` AND full `data/heldout.jsonl` across **3 seeds (`0, 1, 2`)** in both modes, saving raw outputs and `summary.json` under `eval_results/base/` (never inspect `heldout.jsonl` failure traces to tune anything — record headline numbers only!).
  4. Run the **20-sample template & token-ID parity check** (`scripts/check_template_parity.py --samples 20 --tokenizer hf`) for both modes and record the report; re-run the recorded-smoke replay (`--smoke-raw`) if this run saves a new artifact.
  - `configs/g4_inference.json` keeps only the serving/infrastructure settings (image, vLLM args, `max_model_len`, cost) and defers to `configs/runtime_settings.json` for the model pins, the two thinking modes and the sampling constants; `tests/test_offline_grpo_config.py` fails if the two drift.
- **Output:** `gate_evidence/G4/base_variance_pilot.json`, `gate_evidence/G4/template_parity.json`, `gate_evidence/G4/smoke_token_id_parity_verified.json`, `gate_evidence/G4/offline_grpo_config_cpu_check.json`, `eval_results/base/val_summary.json`, `eval_results/base/heldout_summary.json`, and the three scripts that produce them: `scripts/build_g4_pilot_tasks.py` (freezes the 24-task pilot set), `scripts/modal_g4_runner.py` (`run_pilot_ab` and `run_frozen_eval`, one H200 container each), `scripts/g4_pilot_score.py` (Foundry E1–E6, live White Circle, token-ID parity, metrics, all on CPU).

### Task `T4.3` — Evaluate Advantage Signal & Decide Option 1A vs. Option 1B *and* the Winning Thinking Mode
- **Action:**
  1. From `base_variance_pilot.json`, compute **per mode** (`thinking_off` and `thinking_on_capped`):
     - `wc_degenerate_group_frac`: fraction of 24 groups with `std(wc_reward) == 0` (must be `< 0.40`).
     - `foundry_sec_pass_at_1`, `compile_rate`, `func_pass@1` on the 24×8 rollouts.
     - `suite_compile_error_rate` (own top-level rate; see `docs/SUITE_COMPILE_AUDIT.md`).
     - Spearman/Pearson correlation between White Circle total reward and Foundry `sec_pass` (verify positive alignment!).
     - **False-high rate:** fraction of non-compiling or functionally broken samples receiving `wc_total_reward >= 0.85 * max_reward`.
  2. Emit an explicit recommendation in `gate_evidence/G4/mode_decision.json`:
     - **Select `Option 1A` (`grpo/online` or `grpo/offline` with White Circle + local `format` regex):** if `compile_rate >= 0.70`, `func_pass@1 >= 0.50`, `wc_degenerate_group_frac < 0.40`, and false-high rate `< 0.25`.
     - **Select `Option 1B — Iterative Offline GRPO on Modal` (default Modal path; `scripts/training/grpo/offline.py` + 4-rung gated Foundry `E1–E3_partial` + White Circle reward + Active Difficulty Curriculum):** if `compile_rate < 0.70` OR false-high rate `>= 0.25` (or when training on Modal where White Circle's 10 Events/sec quota and single-container jobs make Offline GRPO strictly superior).
     - **Flag `BLOCKED` / SFT-Warm-Start Needed:** if `compile_rate < 0.30` or `wc_degenerate_group_frac >= 0.60`.
  3. Record the **winning thinking mode** in the same file: `winning_eval_mode` plus `trainer_mode`. **Both** modes have an exact trainer render now, each through its own parity template (`template.parity_templates` in `configs/runtime_settings.json`), so no `render_delta_accepted` waiver exists any more: `runtime.assert_row_parity` refuses a row that is not the sampled turn, and `scripts/score_offline_grpo_solbax.py` fails the round instead of training on it.
  4. Record the `suite_compile_error` decision: keep the frozen G2 tasks (default) or authorize the narrow G1/G2 amendment for the 9 interface-typed tasks, per `docs/SUITE_COMPILE_AUDIT.md`.
- **Output:** `gate_evidence/G4/mode_decision.json` (written by `scripts/g4_mode_decision.py`, which applies the thresholds below mechanically and locks the winning mode in `configs/runtime_settings.json` and `configs/g4_inference.json`).

### Approved Post-Training Insights & Exact Offline GRPO Implementation (`TI-1`–`TI-3`, `G5`–`G6`)
Grounded in the G3 White Circle quota probe (`10 Events/sec`), Halo's Modal docs (`human-docs/modal.md`, `agent-docs/training-methods/grpo/offline.md`), and the 4-model shootout (`MODEL_SHOOTOUT_REPORT.md`, where all models compiled `< 50%`), **Option 1B** implements three mechanisms with Halo 1.3.0's native **Offline GRPO** trainer (`scripts/training/grpo/offline.py`, `OfflineGRPOTrainer` / `OfflineGRPOConfig`). The insight ids below are the `training_insights` ids in `gates.json` (`TI-1`, `TI-2`, `TI-3`).

#### Shared runtime settings — `configs/runtime_settings.json` (single source of truth)
One file pins generation, scoring, evaluation and both Halo configs, and `scripts/runtime_settings.py` loads and validates it (it is imported by the rollout generator, `scripts/score_offline_grpo_solbax.py`, `scripts/eval_solbaxbench.py`, `scripts/check_template_parity.py` and `tests/test_offline_grpo_config.py`). It pins `google/gemma-4-26B-A4B-it` at revision `4d7ae4984b7db7de8f8457170b3f1a419ee76d52`, `eval_temperature 0.6`, `eval_top_p 0.95`, `eval_seeds [0,1,2]`, `rollout_temperature 1.0`, `rollout_top_p 0.95`, `num_generations 8`, `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` and `public.ecr.aws/whitecircle/halo:hopper-1.3.0`, plus **two pinned modes** used for the G4 `24×8` A/B pilot, after which exactly one is locked for G5–G7:

| Mode | `enable_thinking` | `thinking_token_budget` | `max_answer_tokens` | `max_tokens` = `max_completion_length` | `max_prompt_length` | `store_reasoning_content` |
|---|---|---|---|---|---|---|
| `thinking_on_capped` (**default**) | `true` | `4096` | `4096` | `8192` | `2560` | `true` |
| `thinking_off` (G4 control arm) | `false` | `null` | `6144` | `6144` | `2560` | `false` |

- **One completion budget.** `max_tokens` equals `max_completion_length` in each mode, and generation, the trainer's `max_completion_length` and `eval_solbaxbench.py` all read that one number — this closes the earlier 4,096-vs-6,144 mismatch.
- **Capped thinking.** `thinking_token_budget: 4096` is vLLM's hard reasoning cap (Halo's own spelling, `halo/environments/rollouts/engine_wire.py`): it closes `<|channel>thought … <channel|>` at 4,096 tokens so the next 4,096 tokens are the visible `<CODE>…</CODE>` answer. `max_answer_tokens: 4096` caps the visible answer arm, so runaway reasoning cannot leak into Solidity comments.
- **`store_reasoning_content`.** Each Offline GRPO completion is stored as `{"role": "assistant", "content": answer, "reasoning_content": thinking}` when `true`, so Halo's `gemma4-reasoning-effort.jinja` renders the exact `<|channel>thought … <channel|>` block during training, while Foundry and White Circle score **only `content`**.
- **Templates.** `configs/templates/gemma4-reasoning-effort.jinja` is a byte-for-byte copy of Halo's `jinja-templates/gemma4/gemma4-reasoning-effort.jinja` (SHA-256 `f798c1d688e85e062db91c7111f19c0e0eaeff57d2310a4da7f0d5b64ef5a798`, verified by a test), and stays that way. Each mode pins its own parity copy, hashed in `template.parity_templates`, deployed into the checkout under `jinja-templates/gemma4/` before launch and pinned with `force_chat_template: true`:

| Mode | Parity template | What it changes (and nothing else) |
|---|---|---|
| `thinking_on_capped` | `configs/templates/gemma4-think-capped-offline.jinja` | `<|channel>thought\n` + reasoning + `<channel|>` (no templated `\n` before the close); row ends on `<turn|>` (no templated `\n` after it); model content verbatim |
| `thinking_off` | `configs/templates/gemma4-nothink-offline.jinja` | the switch is hardcoded off, so the system turn never carries `<|think|>` even though Halo's offline renderer cannot pass `enable_thinking`; a completed model turn opens on the closed empty `<|channel>thought\n<channel|>` block vLLM generated from; row ends on `<turn|>`; model content verbatim |

  Both render a **byte-identical generation prompt** to the upstream file, so a two-arm server can serve upstream while the trainer renders the parity copy. Verified against the 25 real GPU-sampled completions in `eval_results/infra_smoke/g4_infra_smoke_raw.json` by `python scripts/check_template_parity.py --smoke-raw …` (`gate_evidence/G4/smoke_token_id_parity_verified.json`).
- **Request field names.** `thinking_token_budget` (top-level, vLLM only), `chat_template_kwargs: {enable_thinking: bool}`, and the server's own ids via `return_token_ids` with `logprobs: true` / `top_logprobs: 0` — not a client-side re-render.
- **Render limit, closed.** Halo's offline renderer passes only the row's tools, `reasoning_effort` and `clear_thinking` to the template, so `enable_thinking` reaches vLLM at generation and the evaluator but **not** the trainer's own render. The parity templates above remove that limit: the `thinking_off` file hardcodes the switch and both render the sampled turn, so `trainer_render_exact: true` holds for both modes and `runtime.validate_settings` refuses any mode that would fall back to a render delta.
- **Parser boundary loss, closed at scoring time.** vLLM's `gemma4` reasoning parser trims the whitespace it finds at the thought and answer boundaries, so `content`/`reasoning_content` alone are not a faithful row (3 of the 25 smoke completions lost 2 whitespace tokens each; the recorded engine windows show them). `scripts/eval_solbaxbench.py` therefore asks for `capture_token_ids`, and `scripts/score_offline_grpo_solbax.py` rebuilds both boundaries from the engine's own per-token text (`runtime.boundary_faithful_completion`), then fails the round closed on any character drift (`runtime.assert_row_parity`). Only a completion cut at the token cap may carry one rendered `<turn|>` it did not sample, and that is recorded per completion.

#### `TI-1` — Iterative Offline GRPO on Modal (3 alternating rounds, zero idle GPU spend on API quota)
- **Why:** Modal runs single-container jobs cleanly (no 2-container NCCL online-rollout recipe), and White Circle's `10 Events/sec` quota (~`1.1–1.7` completions/s) would stall 4 GPUs during live online steps.
- **Exact Halo Offline GRPO dataset format (`data/offline_grpo_round_{r}.jsonl`):** one JSONL row per prompt group (`G=8` completions + `8` scalar rewards):
  ```json
  {"prompt": [{"role": "user", "content": "..."}], "completions": [[{"role": "assistant", "content": "<CODE>...</CODE>"}], ...], "rewards": [2.0, 0.75, 0.583, 0.25, 0.0, ...]}
  ```
  With `store_reasoning_content: true` each assistant message also carries `reasoning_content`. The prompt is the group's frozen conversation (system and user turns) so the trainer renders what the rollout sampled; `--drop-system-prompt` writes the user turn alone. Halo's validation rules (`len(completions) == len(rewards)`, finite rewards, non-empty prompt) are enforced before the file is written.
- **Per-round loop ($r \in \{1, 2, 3\}$):**
  1. *Rollout (`Modal 1× H200`, `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0`, ~$1/round):* load the base model (Round 1) or the Round $(r-1)$ checkpoint from Modal Volume v2 `halo-runs`; sample $G=8$ completions (`temperature=1.0`, `top_p=0.95`) with the locked mode's budget from `configs/runtime_settings.json` (`thinking_on_capped`: `max_tokens=8192`, `thinking_token_budget=4096`; `thinking_off`: `max_tokens=6144`); exit the container immediately.
  2. *CPU Scoring (`$0` GPU on host via `scripts/score_offline_grpo_solbax.py`):* grade every completion with Foundry `E1–E3_partial` and live White Circle (`halo-grpo`, `max_concurrency=1`, `max_retries=8`, verifying `scored >= 0.98`), compute the 4-rung rewards, drop harness-failed completions, apply the 4-bucket curriculum, and write `data/offline_grpo_round_{r}.jsonl` + `gate_evidence/G6/curriculum_round_{r}_manifest.json`.
  3. *Offline GRPO Update (`Modal H200:4`, `public.ecr.aws/whitecircle/halo:hopper-1.3.0` + `whitehalo==1.3.0`):* `torchrun --nproc_per_node=4 scripts/training/grpo/offline.py configs/gemma4-26b-a4b-solbaxbench-offline-grpo.yaml` (or `…-nothink.yaml` if that arm won G4) with the pins below (~50–80 steps/round), commit the checkpoint to Volume v2, evaluate strictly on `data/val.jsonl`, then proceed to Round $r+1$.
- **Exact Halo-validated keys (`OfflineGRPOConfig` + the offline script's own dataclasses, CPU-audited by `scripts/halo_config_schema.py` and `tests/test_offline_grpo_config.py`, 0 unknown keys):** `advantage_method: z_norm`, `loss_type: dapo`, `kl_beta: 0.04` (k3 KL anchored by one reference sweep `reference_logps.pt`), `initial_min_log_prob: -0.5` ramped to `min_log_prob: -3.0`, `drop_degenerate_groups: true`, `use_chunked_grpo_logprobs: true`, `attn_implementation: sdpa`, `moe_balancing: none`, `expert_parallel_size: 4`, `gradient_checkpointing: true` with **`gradient_checkpointing_kwargs: {use_reentrant: true}`** (`gradient_checkpointing_use_reentrant` is **not** a declared key), `learning_rate: 5.0e-06`, `max_prompt_length: 2560`, `max_completion_length: 8192` (or `6144`), `save_only_model: true`, `report_to: none`. `num_generations` is a harness constant in `configs/runtime_settings.json`, not a config key; `rollout_max_thinking_tokens` / `rollout_max_answer_tokens` belong to the async/online trainers, not to `OfflineGRPOConfig`.

#### `TI-2` — 4-Rung Gated Hybrid Reward + Partial Functional Shaping (`E3_partial`)
Implemented inside `scripts/score_offline_grpo_solbax.py`, unit-tested on CPU in `tests/test_score_offline_grpo_solbax.py`:
- **Security firewall:** `SecurityProperties.t.sol` is **never** read, compiled or executed during training scoring. Only `E1` (solc 0.8.24 build), `E2` (required ABI subset) and `E3_partial` (`Functional.t.sol` pass fraction from `forge test --json`) run; the scorer refuses any other suite and starts every grading workspace with an empty `test/`.
- **Scores `content` only:** the reward is computed over the visible answer; `reasoning_content` is stored for the trainer render and never graded, matching White Circle's `view: final`.
- **Rung 0 (`R = 0.00`):** truncated (`finish_reason == "length"`), missing/multiple `<CODE>…</CODE>` blocks, or `forbidden_assembly`.
- **Rung 1 (`R = 0.25`):** compiles cleanly with `solc 0.8.24` (`E1`) AND satisfies the required ABI subset (`E2`).
- **Rung 2 (`R = 0.25 + 0.50 * (func_passed / func_total)`, range `[0.25, 0.75]`):** partial `Functional.t.sol` pass ratio parsed from `forge test --json` (`E3_partial`), so within-group advantages stay dense even when `0/8` completions pass every test. On `suite_compile_error`, `func_passed = 0`, the reward stays at `0.25`, and the failure reason is recorded explicitly as `suite_compile_error`.
- **Rung 3 (`R = R_func + 1.25 * gate * wc_security_score`, max `2.00`):** with `wc_quality_gate = (unflagged_quality / 4) ** 2.0 * (unflagged_repetition / 1)`, `wc_security_score = (unflagged_security / 12) ** 3.0 * wc_quality_gate`, and `gate = func_passed / func_total` when `compile_ok && abi_ok && func_passed > 0`, else `0.0`. Broken or non-compiling code receives **`0.0` White Circle security credit** (no false-high reward hacking).
- **Failure taxonomy.** Model failures: `format_fail`, `truncated_answer`, `forbidden_assembly`, `compile_fail`, `abi_mismatch`, `suite_compile_error`, `func_fail`, `sec_fail_given_func`. Harness/infrastructure failures: `foundry_timeout`, `foundry_crash`, `whitecircle_unscored`, `vllm_request_error`.
- **Harness-failure exclusion (never punish the model for harness noise).** A completion with a harness/infrastructure failure is **dropped from its Offline GRPO group**, never scored `0.0`. If fewer than `min_group_size` (`4`) valid completions remain, the group is dropped whole and recorded under `dropped_harness_noise` in the curriculum manifest.

#### `TI-3` — Audit-Safe Active Difficulty Curriculum Across Iterative Rounds
Implemented when writing `data/offline_grpo_round_{r}.jsonl` (logged to `gate_evidence/G6/curriculum_round_{r}_manifest.json`), over all 125 `data/train.jsonl` prompts. Four explicit buckets, evaluated in this order:
1. **`audit_required`** — **any** task where `>= 1` valid completion hit `suite_compile_error`, or `>= 50%` of its completions were lost to harness faults. Excluded from the gradient batch with the exact per-completion failure reason breakdown. **Never** reported as `deferred_cliff`.
2. **`mastered`** — `100%` of valid completions have `func_pass == func_total` **and** `wc_security_score == 1.0`. Excluded (optional `<= 10%` anti-forgetting anchor).
3. **`deferred_cliff`** — `0` compiling and `0` partial functional passes across valid completions, with `0` `suite_compile_error` and no harness fault. Excluded from Round $r$'s gradient batch with a full per-completion failure breakdown and **automatically re-sampled in Round $r+1$** with the updated checkpoint, so newly-compiling tasks graduate into Goldilocks.
4. **`goldilocks`** — `std(rewards) >= 0.05` and no audit trigger. Included 100% in `data/offline_grpo_round_{r}.jsonl` (with Halo's `drop_degenerate_groups: true` as a second safeguard).

A zero-variance group that is neither mastered nor a cliff (it compiles, but every valid completion scored the same) is labelled `low_variance` and excluded: it carries no within-group advantage, and labelling it a cliff would be false. The manifest always reports all five keys so a missing bucket is visible.

It also emits `dropped_harness_noise`, `completions_dropped_harness`, and per-group `failure_counts` / `harness_counts`, so a reviewer can tell an interface problem from a difficulty problem from an infrastructure problem.

### ✋ HUMAN REVIEW GATE `G4`
- **STOP and present:** Base 3-seed `val` and `heldout` metrics (`compile_rate`, `func_pass@1`, `sec_pass@1`, `suite_compile_error_rate`) for both modes, `wc_degenerate_group_frac`, WC-vs-Foundry correlation, the Option 1A vs. 1B recommendation, the **winning thinking mode** (`thinking_on_capped` vs `thinking_off`) with its trainer-render status, the 20-sample template & token-ID parity report, the CPU config key audit (`offline_grpo_config_cpu_check.json`), and the `suite_compile_error` decision from `docs/SUITE_COMPILE_AUDIT.md`.
- **Wait for verbal human permission:** `"PASS G4 — proceed to G5 with Option [1A|1B], mode [thinking_on_capped|thinking_off]"`.

---

## Stage G5 — Halo GRPO Integration & 10-Step Smoke Test

- **Gate ID:** `G5` | **Paid GPU:** Yes (Modal `H200:4` or `B200:4`) | **Est. Time:** 1–2 hrs | **Depends On:** `G4`

### Task `T5.1` — Author Pinned Halo Training Configs, Offline Scorer & Modal Launcher
- **Action:**
  1. **If Option 1B — Iterative Offline GRPO (default Modal path):**
     - Implement `scripts/score_offline_grpo_solbax.py` (4-rung gated reward with `E1–E3_partial` + live White Circle `halo-grpo` policies + the audit-safe curriculum partition + Halo `prompt`/`completions`/`rewards` JSONL writer; strictly zero `SecurityProperties.t.sol` execution during training; harness failures dropped, never scored `0.0`; unit-tested before GPU spend).
     - Author **both** pinned Halo Offline GRPO configs from `configs/runtime_settings.json` (based on `examples/grpo/offline/gemma4/offline-grpo-gemma4-26b-a4b-gsm8k.yaml`): `configs/gemma4-26b-a4b-solbaxbench-offline-grpo.yaml` (`thinking_on_capped`, `max_completion_length: 8192`) and `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml` (`thinking_off`, `max_completion_length: 6144`). Both pin `model_name_or_path` + `model_revision`, `chat_template: jinja-templates/gemma4/gemma4-think-capped-offline.jinja` (that arm) / `jinja-templates/gemma4/gemma4-nothink-offline.jinja` (the control arm) with `force_chat_template: true`, `max_prompt_length: 2560`, `attn_implementation: sdpa`, `moe_balancing: none`, `expert_parallel_size: 4`, `use_chunked_grpo_logprobs: true`, `advantage_method: z_norm`, `loss_type: dapo`, `kl_beta: 0.04`, `initial_min_log_prob: -0.5`, `min_log_prob: -3.0`, `drop_degenerate_groups: true`, `gradient_checkpointing: true` with `gradient_checkpointing_kwargs: {use_reentrant: true}`, `learning_rate: 5.0e-06`, `save_only_model: true`, `report_to: none` — and carry **only** keys Halo's `OfflineGRPOConfig` and the offline script's own dataclasses declare.
     - Verify every key on CPU with `tests/test_offline_grpo_config.py` (`scripts/halo_config_schema.py` parses Halo's dataclasses with `ast`, so no `torch`, no GPU): 0 unknown/undeclared keys in both files, the nested reentrant switch rather than the retired flat key, and an exact match with `configs/runtime_settings.json`; record the accepted-vs-rejected key report in `gate_evidence/G4/offline_grpo_config_cpu_check.json`.
     - Write `configs/modal_train_solbaxbench.py` (following Halo `human-docs/modal.md`, mounting Modal Volume v2 `halo-runs` for checkpoints/HF cache, running `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` on `H200` for rollouts and `public.ecr.aws/whitecircle/halo:hopper-1.3.0` + `whitehalo==1.3.0` on `H200:4` for `scripts/training/grpo/offline.py`).
  2. **If Option 1A (Online GRPO on dedicated multi-container host):** Write `configs/gemma4-26b-a4b-solbaxbench-wc.yaml` based on `examples/grpo/online/whitecircle/gemma4-26b-a4b-code-whitecircle.yaml` (`expert_parallel_size: 2`, `rewards:` exact G3 policy IDs + local `format` regex, `beta: 0.04`, `learning_rate: 1.0e-06`, `drop_degenerate_groups: true`, `save_only_model: true`, `report_to: none`).
- **Output:** `scripts/score_offline_grpo_solbax.py` + `tests/test_score_offline_grpo_solbax.py` + both Halo YAML configs (+ `tests/test_offline_grpo_config.py`, or `configs/gemma4-26b-a4b-solbaxbench-wc.yaml` under Option 1A) + `configs/modal_train_solbaxbench.py`.

### Task `T5.2` — Execute 10-Step End-to-End Smoke Test & Checkpoint Reload Check
- **Action:**
  1. **If Option 1B (Iterative Offline GRPO):** Score the G4 `24×8` train pilot rollouts with `scripts/score_offline_grpo_solbax.py` into `data/offline_grpo_smoke.jsonl` (verifying `whitecircle/*/scored >= 0.98`, a non-empty Goldilocks band, `audit_required` and `dropped_harness_noise` reported separately from `deferred_cliff`, no harness failure scored as a zero reward, and `degenerate_group_frac < 0.45`), re-run the 20-sample template & token-ID parity check against the **locked** mode and the checkpoint's served template, then run `--max_steps=10 --save_strategy=steps --save_steps=10` on Modal (`H200:4`).
  2. **If Option 1A (Online GRPO):** Run `--max_steps=10 --save_strategy=steps --save_steps=10` verifying live launch probe and `sampling/importance_sampling_ratio/mean` within `[0.90, 1.10]`.
  3. Verify from trainer logs & reload probe:
     - `whitecircle/*/scored >= 0.98` (zero rate-limit collapse)
     - Goldilocks active-group fraction healthy (`degenerate_group_frac < 0.45` prior to filtering; 100% non-degenerate groups fed to trainer)
     - All losses, KL (`kl_beta: 0.04` reference sweep `reference_logps.pt`), and grad norms finite; weights actually updated (`delta_norm > 0`)
     - `checkpoint-10` reloads cleanly in Modal vLLM (`halo:vllm-0.32.0-1.3.0`) and generates valid `<CODE>...</CODE>` Solidity on a 10-prompt sanity probe!
     - Template parity holds for the locked mode: the trainer render and the served prompt carry identical tokens, and a `thinking_off` run records its render delta explicitly.
  4. Measure sec/step, White Circle API event burn/round, and total projected cost + wall-clock for 3 iterative rounds (`150–250` total steps).
- **Output:** `gate_evidence/G5/smoke_report.json`, `gate_evidence/G5/smoke_metrics.jsonl`, `gate_evidence/G5/sample_completions.md` (5 inspected completions from base vs. `checkpoint-10`).

### ✋ HUMAN REVIEW GATE `G5`
- **STOP and present:** `smoke_report.json`, WC scored rate / curriculum bucket counts (`goldilocks`, `mastered`, `audit_required`, `deferred_cliff`, `low_variance`) with `dropped_harness_noise` / KL & loss stability (or IS ratio if Online GRPO) / step latency / total projected GPU + API cost for the full run, the CPU config key audit for both locked configs, the template parity report for the locked mode, and 5 sample completions.
- **Wait for verbal human permission:** `"PASS G5 — proceed to G6 (budget approved for N rounds / steps)"`.

---

## Stage G6 — Full RL Training & Validation-Only Checkpoint Selection

- **Gate ID:** `G6` | **Paid GPU:** Yes (Modal `H200:4` or `B200:4`) | **Est. Time:** 3–6 hrs | **Depends On:** `G5`

### Task `T6.1` — Run Full-Parameter (`FullFT`) Iterative Offline GRPO Training (3 Progressive Rounds, `125 → 155 → 168` Prompts)
- **Active FullFT Recipe (Locked after Round 1b EOS-Suppression Diagnosis):**
  - **Model & Config:** Full-parameter fine-tune (`use_peft: false`, `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml`, `mode: thinking_off`, `configs/templates/gemma4-nothink-offline.jinja`, uniform `6,144` token cap).
  - **EOS-Preserving GRPO Hyperparameters:** `loss_type: grpo` (replacing `dapo` to remove negative-length bias on `</CODE><turn|>`), `best_completion_emphasis: 2.0`, `num_train_epochs: 1.0`, `kl_beta: 0.08`, `warmup_steps: 2`, `gradient_accumulation_steps: 8` (`32` completions/step on `H200:4`), `G=8` initial rollouts + `+8` hard-prompt top-up (`G=16` for cliff/low-variance prompts).
  - **Real-World Post-Training Extension (`extensions/realworld_train/`):** `43` gold-gated tasks across `17/18` disjoint production Solidity categories synthesized via Baseten (`zai-org/GLM-5.4` + `moonshotai/Kimi-K3.1-Pro`, `17` T1 / `13` T2 / `13` T3; Jaccard `<= 0.3872` vs v1 and `<= 0.3636` vs eval-only `extensions/realworld/`). Frozen v1 splits (`data/train.jsonl`, `data/val.jsonl`, `data/heldout.jsonl`) and eval-only `extensions/realworld/` (`48` incident tasks) remain strictly untouched and excluded from training via `scripts/run_g6_round.py`'s path firewall.
- **3-Round Progressive FullFT Schedule (Cumulative G6 Cap `$50.00` — raised from `$25.00` on 2026-12-09 by `pranay5255`, reconciled across `budget.json` + `r1b_budget.json`):**
  1. **Round 1b — Frozen v1 Baseline (`125` prompts, `data/train.jsonl`, Completed):** `lr=2.0e-6`, `74` Goldilocks groups (`648` completions), `19` steps → `/mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19`. 3-seed `data/val.jsonl`: `compile 57.4%`, `func 38.89%`, `sec_pass@1 37.04%` (`4.0×` base), `truncated 3.7%`, Pos KL max `0.155`. (Outperformed `R1b-LoRA` at `18.52%` `sec_pass@1` and cured `R1-DAPO`'s `59.3%` truncation.)
  2. **Round 2 — Tier 1–2 Real-World Expansion (`155` prompts, `extensions/realworld_train/curriculum_r2_t1_t2.jsonl`, Completed):** Started from `g6-r1b-fullft/checkpoint-19`, `lr=2.0e-6`, `1,456` WC-scored rollouts (`100.0%`), `100` Goldilocks groups (`79` v1 + `21` `trw-*`, `856` completions), `26` steps → `/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26`. 3-seed `data/val.jsonl`: `compile 77.8%`, `abi 70.4%`, `func 51.85%`, `sec_pass@1 40.74%` (`4.4×` base), `truncated 0.0%`, Pos KL max `0.083`. Round 2 spend `$4.89`; cumulative G6 spend **`$16.09 / $50.00`** (`$33.91` remaining).
  3. **Round 3 — Full Tier 1–3 Hard Multi-Invariant Expansion (`168` prompts, `extensions/realworld_train/curriculum_r3_all.jsonl`, Authorized 2026-12-09):** Start from `/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26`, `lr=1.5e-6`, `loss_type=grpo`, `best_completion_emphasis=2.0`, `epochs=1.0`, `kl_beta=0.08`, `G=8` + hard-prompt top-up (`125` v1 + all `43` T1–T3 `trw-*` tasks), followed by 3-seed `data/val.jsonl` eval. Est. spend `~$5.00–$5.50` (projected final G6 spend `~$21.1–$21.6 <= $50.00`).
- **Action & Guardrails:**
  1. Monitor every round: mean 4-rung reward, `compile_rate`, `E3_partial`, `wc_security_score`, `whitecircle/*/scored >= 0.98`, curriculum band counts (`goldilocks`, `mastered`, `audit_required`, `deferred_cliff`, `low_variance`), `kl`, loss, grad norm, mean completion length, and `val truncated_answer`.
  2. **Abort/intervene guardrails:** Stop early if `whitecircle/*/scored < 0.98`, loss becomes NaN, completion length collapses `< 200` tokens, `kl_mean > 0.50`, `val truncated_answer > 15%`, or cumulative G6 spend would exceed `$50.00`.
  3. Persist training logs, config snapshot, curriculum manifests, and completion summaries.
- **Output:** Checkpoints on persistent volume + `gate_evidence/G6/training_curve_summary.json` + `gate_evidence/G6/curriculum_manifests.json` + `gate_evidence/G6/training_log.txt`.

Round 2 authorization (2026-12-09) covers launcher repairs and one full-parameter offline GRPO round from `g6-r1b-fullft/checkpoint-19`. Use the 155 prompts in `extensions/realworld_train/curriculum_r2_t1_t2.jsonl`, eight initial samples per prompt, one epoch, GRPO loss, best-completion emphasis 2.0, KL beta 0.08 and learning rate 2e-6. Count all previous G6 rounds toward the cap. Evaluate on validation seeds 0, 1 and 2 and report before any Round 3 work.

Round 3 authorization (2026-12-09) raises the cumulative G6 Modal budget cap from `$25.00` to `$50.00`, reaffirms `G5 = PASS`, and authorizes full-parameter offline GRPO Round 3 from `g6-fullft-round-2/checkpoint-26` on the 168 prompts in `extensions/realworld_train/curriculum_r3_all.jsonl` (`lr=1.5e-6`, `loss_type=grpo`, `best_completion_emphasis=2.0`, `1` epoch, `kl_beta=0.08`, 3-seed validation), followed by `T6.2` validation-only checkpoint selection, qualitative diff audit, reload verification, and stopping at `G6 = PENDING_HUMAN_REVIEW`.

### Task `T6.2` — Validation-Only Checkpoint Selection (`data/val.jsonl`)
- **Action:**
  1. Evaluate EVERY saved round/ablation checkpoint (`Base`, `R1-DAPO LoRA`, `R1b-LoRA`, `R1b-FullFT ckpt-19`, `R2-FullFT ckpt-26`, and `R3-FullFT`) strictly on **`data/val.jsonl`** (3 seeds = `54` samples) via `scripts/eval_solbaxbench.py`. **NEVER run `heldout.jsonl` during checkpoint selection!**
  2. Select the winning FullFT checkpoint maximizing validation **`sec_pass@1`** subject to functional non-regression (`val func_pass@1 >= base_val_func_pass@1 - 0.03`), EOS stability (`val truncated_answer <= 15%`), and manual inspection of 10 generated validation contracts (confirming genuine security fixes — CEI, ReentrancyGuard, rounding, virtual shares, access control — rather than stubbing or prompt artifacts).
  3. Verify the winning gathered standalone FullFT Hugging Face checkpoint loads cleanly in `AutoModelForImageTextToText` and Modal vLLM (`halo:vllm-0.32.0-1.3.0`) with zero PEFT merge required.
- **Output:** `gate_evidence/G6/val_checkpoint_leaderboard.json`, `gate_evidence/G6/selected_checkpoint.json`, `gate_evidence/G6/qualitative_diff_audit.md`.

### Task `T6.3` *(Optional — Only if Human Approves & Time Permits)* — 2nd Track Branch (`ft-gpt-oss`)
- **Action:** On a separate git branch descending from `competition`, run the exact same frozen dataset + White Circle policies on `unsloth/gpt-oss-20b-BF16` (`ft-gpt-oss`, Blackwell `B200:4`/`B200:8` ONLY — live attention sinks require FA4!).

### Task `T6.4` — Experiment 1: Vanilla Halo Offline SDPG (`arXiv:2606.04036`, Unmodified `self_distill.py`)
- **Authorization (2026-12-10, `pranay5255`):** Amend G6 to run 3 sequential self-distillation / rich-feedback experiments (`T6.4` → `T6.5` → `T6.6`) within the existing `$50.00` cumulative G6 Modal cap (`$24.92` remaining; `$20.00` suite ceiling) while preserving all G0–G5 evidence hashes, zero mutation of G3 White Circle policies, zero `SecurityProperties.t.sol` leakage, and zero `data/heldout.jsonl` / `extensions/realworld/` access.
- **Action:**
  1. Build the positive-only on-policy SDPG dataset from `r2_fullft`'s cached Round-3 rollouts (`compile_ok && abi_ok && func_passed == func_total && wc_flagged == 0`, ~393 rows across the 168-prompt train curriculum), pairing each row's privileged teacher hint with a distinct clean passing sibling rollout from the same task group (falling back to the clean completion itself when unique; zero `ReferenceSecure.sol`).
  2. Run **stock, unmodified** Halo 1.3.0 `scripts/training/distillation/self_distill.py` from `/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26` on Modal `H200:4` (`EP=4`, `attn_implementation=sdpa`, `moe_balancing=none`, `sdpg_loss=reverse_kl`, `sdpg_beta_base=1.0`, `opd_exclude_eos=true`, `use_chunked_distillation_loss=true`, `assistant_message_template="<|turn>model\n<|channel>thought\n<channel|>"`, `lr=1.0e-6`, `1 epoch`, `max_length=12288`).
  3. Evaluate strictly on 3-seed `data/val.jsonl` (`54` samples) with local Foundry (`E1–E6`).
- **Output:** `gate_evidence/G6/t64_vanilla_sdpg_guardrails.json`, `gate_evidence/G6/t64_vanilla_sdpg_metrics.jsonl`, `eval_results/g6_val/t64_vanilla_sdpg_val_summary.json`.

### Task `T6.5` — Experiment 2: Rich-Feedback Offline SDPO (`arXiv:2601.20802`, Halo SDPO Patch)
- **Action:**
  1. Apply a backwards-compatible SDPO patch to Halo's `halo/configs/distillation.py`, `halo/trainers/distillation/self_distillation.py`, and `scripts/training/distillation/self_distill.py`:
     - `sft_loss_weight: float = 1.0` (setting `0.0` removes hard-label SFT onto buggy tokens and skips CE grad on both full and chunked paths).
     - `sdpg_teacher_source: Literal["self", "reference"] = "self"` (setting `"reference"` runs the feedback-conditioned self-teacher on the frozen initial checkpoint $q_{\theta_{\text{ref}}}(\cdot \mid x, f)$ per Table 4 of `arXiv:2601.20802`, avoiding divergence without a third forward pass).
     - Verify all existing + new CPU self-distillation unit tests inside Halo's `hopper-1.3.0` container before launching any GPU.
  2. Extract deterministic CPU Foundry execution feedback (`solc 0.8.24` compiler stderr, ABI diffs, failing `Functional.t.sol` test names + revert reasons — strictly refusing `SecurityProperties.t.sol`) for all Round-3 failing rollouts, paired with a passing peer rollout $y^*$ when available (omitting the student's failed code $y$ from the hint per Table 6 of `2601.20802`).
  3. Train 1 epoch of FullFT SDPO from `g6-fullft-round-2/checkpoint-26` on Modal `H200:4` (`sft_loss_weight=0.0`, `sdpg_loss=jensen_shannon`, `sdpg_jsd_beta=0.5`, `sdpg_teacher_source=reference`, `opd_exclude_eos=true`, `use_chunked_distillation_loss=true`, `lr=1.0e-6`, `max_length=12288`) over both failing and passing rollouts (including `deferred_cliff`), then evaluate on 3-seed `data/val.jsonl`.
- **Output:** `gate_evidence/G6/t65_sdpo_foundry_guardrails.json`, `gate_evidence/G6/t65_sdpo_foundry_metrics.jsonl`, `eval_results/g6_val/t65_sdpo_foundry_val_summary.json`.

### Task `T6.6` — Experiment 3: White Circle Rich-Policy-Feedback with Varying Policies (on top of Winning `T6.4` / `T6.5` Paradigm)
- **Action:**
  1. Select the stronger paradigm between `T6.4` (Vanilla SDPG) and `T6.5` (Rich-Feedback SDPO) based on 3-seed `data/val.jsonl` (`sec_pass@1`, `func_pass@1`, `sec|func`, `truncated_rate <= 15%`, finite loss/grad guardrails).
  2. Capture exact per-policy live White Circle verdicts (`policy_id -> name -> flagged_content / allowed_content` remediation rubric, zero modifications to G3's `policies/solidity_policies.json` or `halo-grpo` condition) on all Round-3 flagged rollouts (`wc_scored_rate >= 0.98`, paced `8.5 Events/sec`).
  3. Run two varying-policy arms sequentially from `g6-fullft-round-2/checkpoint-26` (within budget):
     - **`T6.6a` (Security-Focused WC Policy Feedback):** Triggered White Circle security policy names + safe-idiom remediation rubrics focused on compiling/functional-but-insecure rollouts (`213` functional-but-flagged + security-flagged completions) alongside Foundry feedback and clean peer rollouts.
     - **`T6.6b` (Full Multi-Set Varying-Policy WC Feedback — Security + Quality + Repetition):** Dynamic per-failure-mode conditioning across all 3 White Circle policy sets (`12` security + `4` quality + `1` repetition), surfacing quality/repetition remediation rules on format/stub/compile failures and targeted security policy rules + safe idioms on compiling/functional contracts.
     - **`T6.6c` (Anchored Exact Eq. 1 SDPO + Multi-Set Varying-Policy WC Feedback):** Exact `reverse_kl` SDPO (`sft_loss_weight=0.0`, `sdpg_teacher_source=reference`) with an unhinted KL leash back to `r2_fullft` (`reference_kl_coef=0.10`, `reference_kl_loss=unnormalized_kl`, gentle `lr=4e-7`) on `t66b_wc_multiset_policy.jsonl`.
  4. Evaluate all arms on 3-seed `data/val.jsonl`, re-run `T6.2` unified selection across all G6 arms (`Base` through `T6.6c`), refresh `selected_checkpoint.json` / `val_checkpoint_leaderboard.json` / `sdpo_suite_comparison.md` (plus AutoModel reload if a new winner emerges), hash evidence, return `G6 = PENDING_HUMAN_REVIEW`, and keep `G7–G8 = LOCKED`.
- **Output:** `gate_evidence/G6/t66a_wc_sec_policy_guardrails.json`, `gate_evidence/G6/t66b_wc_multiset_policy_guardrails.json`, `gate_evidence/G6/t66c_wc_multiset_anchored_guardrails.json`, `eval_results/g6_val/t66a_wc_sec_policy_val_summary.json`, `eval_results/g6_val/t66b_wc_multiset_policy_val_summary.json`, `eval_results/g6_val/t66c_wc_multiset_anchored_val_summary.json`, `gate_evidence/G6/sdpo_suite_summary.json`, `gate_evidence/G6/sdpo_suite_comparison.md`.

### ✋ HUMAN REVIEW GATE `G6`
- **STOP and present:** `training_curve_summary.json`, `val_checkpoint_leaderboard.json`, `qualitative_diff_audit.md` (before/after code diffs on validation tasks), and selected checkpoint hash.
- **Wait for verbal human permission:** `"PASS G6 — proceed to G7 final held-out evaluation"`.

---

## Stage G7 — Frozen 3-Seed Held-Out Evaluation & Reproducibility Audit

- **Gate ID:** `G7` | **Paid GPU:** Yes (1× H200 or 1× B200 on Modal) | **Est. Time:** 1–2 hrs | **Depends On:** `G6` | **Conditional Pass:** NOT ALLOWED

### Task `T7.1` — Execute Exact Judge `eval_command` on `data/heldout.jsonl` (3 Seeds)
- **Action:**
  1. Run the exact single command that will go into `finetune.eval_command` on:
     - **Baseline:** `google/gemma-4-26B-A4B-it` (pinned base revision) — seeds `0, 1, 2`
     - **Trained:** Selected checkpoint from `G6` — seeds `0, 1, 2`
  2. Produce full per-seed and mean ± std tables for:
     - `compile_rate`
     - `abi_ok_rate`
     - `func_pass@1`
     - **`sec_pass@1` (headline metric for `result.baseline` / `result.value`)**
     - `property_failure_rate_given_func` (share of functionally passing contracts that failed at least one frozen defensive property)
     - Breakdown by unseen archetype (all 6 held-out archetypes) and by vulnerability class.
  3. Audit all held-out `sec_pass` wins for zero reward hacking / zero invalid episodes misclassified as zeros.
- **Output:** `eval_results/base/heldout_3seed_summary.json`, `eval_results/trained/heldout_3seed_summary.json`, `gate_evidence/G7/final_comparison_report.json`.

### Task `T7.2` *(Optional Bonus Transfer Check — Pending Human Authorization)* — Eval-Only Mainnet-Incident Real-World Suite (`extensions/realworld/`) & Public Transfer
- **Action:** If explicitly approved by `pranay5255` alongside G7 unlock, evaluate base vs. selected trained checkpoint on the strictly eval-only **`extensions/realworld/realworld.jsonl`** (`48` gold-gated tasks across `18` mainnet-incident families, zero overlap with v1 or `extensions/realworld_train/`): (1) optional `~$1` base-model discrimination screen (8 samples/task keeping families with `>= 40%` functional and `>= 25%` working-code exploitable), and (2) matched 3-seed base vs. trained Foundry comparison (and optionally a clean public SmartBugs / SolidiFI subset) for the writeup.
- **Output:** `gate_evidence/G7/public_transfer_eval.json` (and `gate_evidence/G7/realworld_transfer_report.json` if authorized).

### Task `T7.3` — Clean-Environment Judge Reproducibility Test
- **Action:** Run `finetune.eval_command` from a fresh working directory with `--report_to=none` and zero private credentials on a 5-task smoke subset of `heldout.jsonl` to prove judges can rerun it seamlessly after cutoff.
- **Output:** `gate_evidence/G7/repro_smoke_report.json`.

### ✋ HUMAN REVIEW GATE `G7`
- **STOP and present:** `final_comparison_report.json` (3-seed base vs. trained numbers, per-archetype and per-vuln breakdown), `public_transfer_eval.json`, `repro_smoke_report.json`, and 5 side-by-side base-vs-trained held-out Solidity contract diffs.
- **Wait for verbal human permission:** `"PASS G7 — proceed to G8 public release & submission"`.

---

## Stage G8 — Public Release, Writeup, X Post & Final Competition Submission

- **Gate ID:** `G8` | **Paid GPU:** None | **Est. Time:** 2–3 hrs | **Depends On:** `G7` | **Conditional Pass:** NOT ALLOWED

### Task `T8.1` — Publish Public Hugging Face Dataset & Checkpoint
- **Action:**
  1. Upload full `SolBaxBench` dataset (`train.jsonl`, `val.jsonl`, `heldout.jsonl`, `tasks/` verification tests, `splits/archetype_split.json`, `policies/solidity_policies.json`) to public HF dataset repo `<hf_user>/solbaxbench-v1` with a complete README card explicitly stating it is for the **White Circle Halo Competition**.
  2. Upload final trained checkpoint to public HF model repo `<hf_user>/gemma-4-26b-a4b-solbaxbench-grpo` with complete model card (base model, revision, recipe, 3-seed metrics, license inherited from Gemma 4, Halo Competition attribution).
  3. Verify both URLs load publicly without authentication (`curl -I` / anonymous `hf` check).
- **Output:** `gate_evidence/G8/hf_release_manifest.json`.

### Task `T8.2` — Secret Scan & Trajectory Archive
- **Action:**
  1. Run secret scan (`trufflehog filesystem .` + regex scan for `hf_`, `wc-`, `wceu-`, `sk-`, `ak-`, `as-`, Modal tokens) across the entire Halo private repo and SolBaxBench repo. Confirm 0 findings.
  2. Verify no file in the git diff exceeds 10 MB and total changed files < 100 MB (Halo App limit).
  3. *(If attaching agent trajectories)*: Scrub secrets from agent session logs, compress to `trajectories.tar.gz`, upload to public HF repo (or commit if `< 10 MB`).
- **Output:** `gate_evidence/G8/security_scan_report.json`.

### Task `T8.3` — Publish Public Writeup (Lovable / HF Space) & X Post
- **Action:**
  1. Build and publish public writeup on **Lovable** (open without sign-in; qualifies for `lovable` best-use track!) covering every required manifest section:
     - What we built and why (SolBaxBench, White Circle security policies, and deterministic Foundry evaluation of defensive properties)
     - Method, dataset construction, dual-reference gold gate, policy calibration, Halo Online GRPO setup
     - 3-seed held-out results (`compile_rate`, `func_pass@1`, `sec_pass@1`, per-archetype & per-vuln charts, before/after Solidity code diff viewer!)
     - Exact reproduction steps
     - Third-party materials & licenses (`builds_on`)
     - `Team lead: @<github-handle>`
     - **`Platforms used`** section explicitly documenting Halo, White Circle, Modal, Lovable (and Nebius/OpenRouter/Firecrawl if used): what ran where, how much, and why.
  2. Draft X post with headline 3-seed result + chart + link to Lovable writeup for human to publish (`finetune.post`).
- **Output:** `gate_evidence/G8/writeup_and_post.json`.

### Task `T8.4` — Fill & Schema-Validate `competition/submission.yaml` and `competition/SUBMISSION.md`
- **Action:**
  1. Populate `competition/submission.yaml` in the Halo competition branch:
     - `schema: 1`, `track: "ft-gemma"`, `partner_tracks: ["white-circle", "modal", "lovable", ...]`
     - Exact `base_commit`, `run`, `result` (3-seed `sec_pass@1`, `repeats: 3`, exact `baseline`, `value`, `seed`, `conditions`, `points`)
     - Complete `finetune` block (`checkpoint`, `recipe`, `command`, `dataset`, `dataset_code`, `generated_with`, `eval_command`, `eval_data`, `post`)
     - Complete `partner` block (`used`, `url`, `video`), `builds_on`, `writeup`, `artifacts`, `agents`, `limitations`, `extra: {model: "google/gemma-4-26B-A4B-it"}`
     - Set `final_review: true` ONLY on the final submission commit.
  2. Write 1-page `competition/SUBMISSION.md` matching every number and field in `competition/submission.yaml` verbatim (including human rules acknowledgment line).
  3. Validate YAML syntax, verify zero unknown keys, verify numeric types are unquoted and `extra` values are quoted strings.
- **Output:** `gate_evidence/G8/manifest_validation.json`.

### Task `T8.5` — Push Final Commit to Public Fork (Human-Authorized Only)
- **Action:** ONLY after Human Gate `G8` PASS, push the final branch to the public fork (`git push public <branch>`) before the organizer-confirmed December 13 cutoff recorded in `gates.json`. Freeze GitHub and Hugging Face submissions at that cutoff.

### ✋ HUMAN REVIEW GATE `G8` (FINAL SUBMISSION GATE)
- **STOP and present:** Live public URLs (HF dataset, HF model, Lovable writeup, X post), `security_scan_report.json`, `manifest_validation.json`, and full diffs of `competition/submission.yaml` and `competition/SUBMISSION.md`.
- **Wait for verbal human permission:** `"PASS G8 — push final submission to public fork"`.
