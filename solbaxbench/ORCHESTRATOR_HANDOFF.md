# SolBaxBench — Orchestrator Playbook & Session Handoff

> **Canonical checkout:** `/root/experiments/halo-private/solbaxbench` (git repo root: `/root/experiments/halo-private`, branch `work`, remote `origin` private, remote `public` submission fork).
> **Do NOT write to `/root/experiments/erogat-short`** (stale pre-sync copy).
> **Snapshot commit:** `deab680e` (`2026-12-09`) · **Tests:** `360 passed, 88 subtests passed` · **Active Modal containers:** `0`.

---

## 1. Read First (Authoritative Docs in Priority Order)

1. **`/root/experiments/halo-private/AGENTS.md`** — Halo Competition rules, submission format, disqualifiers, git limits (`< 10 MB`/file, `< 100 MB` repo diff history), cutoff (**Dec 10, 11:59 PM CET** in Halo manifest / **Dec 13, 2026** on website).
2. **`AGENTS.md`** (in `solbaxbench/`) — SolBaxBench project guide, White Circle setup, gate review discipline.
3. **`gates.json`** — Machine-readable source of truth for gate status (`G0–G8`), task statuses, `training_insights` (`TI-1`–`TI-3`), reviewer decisions, and all SHA-256 evidence hashes.
4. **`TASKS_SPEC.md`** — Step-by-step runbook for `T0.1`–`T8.5` (always keep synchronized with `gates.json` whenever an approved requirement changes).
5. **`SOLBAXBENCH_REPORT.md`** — Experiment rationale, split design, scoring semantics (`E1`–`E6`), target metrics (`>= +10 pp` held-out `sec_pass@1`, `<= 3 pp` `func_pass@1` drop).
6. **Halo docs inside `/root/experiments/halo-private/`** (read before changing any training/serving config):
   - `human-docs/modal.md` (Modal Volume v2, `whitehalo==1.3.0`, ECR images)
   - `human-docs/cookbooks/halo-gemma4-moe-cookbook.md` (`attn_implementation: sdpa`, `moe_balancing: none`, gathered saves)
   - `agent-docs/training-methods/grpo/offline.md` (`OfflineGRPOTrainer`, `loss_type`, `best_completion_emphasis`, `kl_beta`)
   - `agent-docs/optimization/peft.md` (attention + native grouped expert LoRA, `merge_expert_lora_on_save`)

---

## 2. Current Experiment State (`2026-12-09`)

### Gate Status Ledger (`gates.json`)
| Gate | Status | Key Outcome / Verified Evidence |
|---|---|---|
| **G0** | `PASS` | Scope, Halo checkout (`base_commit: 70cd62be9e925056afac9b8fa005bb72573079f8`), offline Foundry + `solc 0.8.24` (`.g0-toolchain/`). |
| **G1** | `PASS` | 26 disjoint archetypes frozen (`splits/archetype_split.json`); approved grader amendment (required ABI subset `expected_abi.issubset`, candidate-caused suite compile errors classified as `suite_compile_error`, not `invalid_episode`). |
| **G2** | `PASS` | 184 gold-gated tasks (`125 train / 18 val / 41 heldout`), `184/184` explicit constructor signatures, `0.0%` flake, max Jaccard `0.5512 <= 0.70`. |
| **G3** | `PASS` | 17 White Circle policies synced to US `solbaxbench` env (`26c8e41c-7a10-4f68-bcef-aa4c040be901`, condition `halo-grpo`): `10/10` control recall, `0/10` secure FP, measured quota **`10 Events/sec`**. |
| **G4** | `PASS` | `24×8` A/B pilot (`thinking_off` vs `thinking_on_capped`) + frozen 3-seed baselines (`$1.41`). Locked **`thinking_off`** (`gemma4-nothink-offline.jinja`, `max_tokens=max_completion_length=6144`, `20/20` engine token-ID parity) + **`Option 1B` (Iterative Offline GRPO on Modal)**. Base 3-seed `val` `sec_pass@1 = 9.26%`, `heldout` `sec_pass@1 = 21.14% ± 3.73%`. |
| **G5** | `PASS` | Option 1 (Full FT) + Option 2 (Attention + Expert LoRA) 10-step smokes on Modal `H200:4` + vLLM reload verified; `60/60` G0–G5 evidence SHA-256 hashes verified intact. |
| **G6** | **`IN_PROGRESS`** | Round 1 + Round 1b completed (`$11.19` of `$25.00` spent; **`$13.81` remaining**). **`R1b-FullFT` (`checkpoint-19`)** quadrupled `val` `sec_pass@1` (`9.26% → 37.04%`). Ready for **Rounds 2 & 3**. |
| **G7** | `LOCKED` | Frozen 3-seed held-out evaluation (`data/heldout.jsonl` + optional real-world eval extension) & clean-env judge repro. |
| **G8** | `LOCKED` | Public HF dataset & model release, secret scan, writeup, X post, `competition/submission.yaml`, authorized push to `public` fork. |

### Verified G6 Round 1b Validation Scoreboard (`data/val.jsonl`, 18 tasks × 3 seeds = `54` samples)
| Arm | Truncated | Mean Ctok | Compile | ABI Match | `func_pass@1` | **`sec_pass@1` (mean ± std)** | Pos KL Max | Modal Volume Checkpoint |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| Base (`4d7ae498…`) | `0/54` (`0%`) | `1,672` | `29.6%` | `27.8%` | `9.26%` | `9.26% ± 3.21%` | — | `/mnt/halo/hf/hub/.../4d7ae498…` |
| R1-DAPO LoRA (2ep, `dapo`, EOS bug) | `32/54` (`59.3%`) | `4,519` | `24.1%` | `20.4%` | `11.11%` | `9.26% ± 8.49%` | `0.318` | `/mnt/halo/checkpoints/g6-lora-round-1/checkpoint-38` |
| R1b-LoRA (`grpo`, `bce=2.0`, 1ep, `1e-5`) | `0/54` (`0%`) | `1,602` | `35.2%` | `33.3%` | `18.52%` | `18.52% ± 8.49%` | `0.091` | `/mnt/halo/checkpoints/g6-r1b-lora/checkpoint-19` |
| **`R1b-FullFT` (`grpo`, `bce=2.0`, 1ep, `2e-6`)** | **`2/54` (`3.7%`)** | `1,760` | **`57.4%`** | **`57.4%`** | **`38.89%`** | **`37.04% ± 6.41%` (`4.0×` base)** | **`0.155`** | **`/mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19`** |

> **Why `loss_type=grpo` + `best_completion_emphasis=2.0` + `1 epoch` + `kl_beta=0.08` is mandatory:** In Round 1, length-weighted `dapo` across 2 epochs gave negative-advantage rows (`361` rows, mean `7,142` chars) ~`1.86×` more token mass than positive rows (`287` rows, mean `4,827` chars), suppressing `P(<turn|> | </CODE>)` and causing `59.3%` truncation. Switching to `loss_type=grpo`, `best_completion_emphasis=2.0`, `1 epoch`, and `kl_beta=0.08` eliminated EOS suppression (`0–3.7%` truncation) and quadrupled `val` `sec_pass@1`.

### Real-World Extensions (Strict Eval vs. Train Separation)
| Directory | Purpose | Count | Provenance | Overlap Proof |
|---|---|---|---|---|
| `extensions/realworld/` | **EVAL-ONLY** (18 mainnet-incident families; NEVER train on these!) | `48` tasks | Mistral Large (`36501f4a`) | Disjoint from v1's 26 archetypes & `realworld_train` |
| `extensions/realworld_train/` | **POST-TRAINING ONLY** (18 disjoint multi-variable families, 3 tiers `T1`/`T2`/`T3`) | `43` tasks (`17` T1, `13` T2, `13` T3) across 17/18 families | **Baseten** `zai-org/GLM-5.4` (`22`) + `moonshotai/Kimi-K3.1-Pro` (`21`), `~$19.11` (`deab680e`) | Max Jaccard `0.3872` vs frozen v1, `0.3636` vs `extensions/realworld/` |

---

## 3. Repository Map (Where Everything Lives)

| Path | Role |
|---|---|
| `configs/runtime_settings.json` + `scripts/runtime_settings.py` | **Single source of truth** for model SHA, Modal images, sampling, `thinking_off` mode, parity templates, and TI-2 reward constants. |
| `configs/g4_inference.json` | Serving/infra settings reconciled against `runtime_settings.json` by `tests/test_offline_grpo_config.py::G4InferenceReconciliationTest`. |
| `configs/templates/gemma4-nothink-offline.jinja` | Locked `thinking_off` parity template (`20/20` exact engine token-ID parity; byte-identical generation prompt to Halo's `gemma4-reasoning-effort.jinja` with `enable_thinking=false`). |
| `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink.yaml` | Pinned Full-FT Offline GRPO YAML (do **not** edit in place — pass Round 2/3 overrides at runtime so G4/G5 hashes stay valid!). |
| `configs/gemma4-26b-a4b-solbaxbench-offline-grpo-nothink-lora.yaml` | Pinned Attention + Expert LoRA Offline GRPO YAML (fallback arm; keep hash intact). |
| `configs/modal_train_solbaxbench.py` | Modal `H200:4` Offline GRPO trainer (`halo:hopper-1.3.0`) + `1× H200` vLLM reload verifier (`halo:vllm-0.32.0-1.3.0`), mounting Modal Volume v2 `halo-runs` and secret `solbaxbench-hf`. |
| `scripts/modal_g6_runner.py` & `scripts/run_g6_round.py` | Resumable 7-stage G6 round orchestrator (`A` G=8 rollout → `B` Foundry `E1–E3_partial` → `C` hard-prompt top-up to G=16 → `D` paced White Circle → `E` TI-2/TI-3 dataset + parity → `F` `H200:4` train → `G` 3-seed `val` eval). Supports `--arm fullft\|lora`, `--train-dataset`, `--loss-type`, `--best-completion-emphasis`, `--epochs`, `--kl-beta`, `--lr`. |
| `scripts/run_g6_r1b_compare.py` | Dual-arm cached-dataset comparison runner (`R1b-LoRA` vs `R1b-FullFT`). |
| `scripts/score_offline_grpo_solbax.py` | TI-2 4-rung reward (`0.0` truncated/assembly → `0.25` compile+ABI → `0.25–0.75` `E3_partial` → `+1.25 * gate * wc_security_score` w/ `wc_quality_gate`), harness-noise exclusion, TI-3 4-bucket curriculum (`goldilocks`, `mastered`, `audit_required`, `deferred_cliff`), `assert_row_parity`. **Hard-forbids `SecurityProperties.t.sol` in training.** |
| `scripts/foundry_grader.py` & `scripts/eval_solbaxbench.py` | Deterministic offline Foundry grader (`solc 0.8.24`, `E1–E6`) and judge `finetune.eval_command` script. |
| `scripts/check_template_parity.py` & `scripts/halo_config_schema.py` | Real Gemma 4 tokenizer (`tokenizers==0.23.3`) parity checker and CPU AST validator against Halo's `OfflineGRPOConfig`. |
| `scripts/synthesize_benchmark.py`, `scripts/synthesize_realworld.py`, `scripts/synthesize_realworld_train.py`, `scripts/export_realworld_train.py` | Multi-provider synthesis (`Mistral`, `OpenAI`, `Baseten` `GLM-5.4` + `Kimi-K3.1-Pro`), dual-reference `verify_gold_gate.py`, Jaccard dedup, and progressive curriculum exporter. |
| `policies/solidity_policies.json` & `gate_evidence/G3/policy_ids.json` | 12 security + 4 quality + 1 repetition White Circle policies synced to `halo-grpo`. |
| `gate_evidence/G0..G6/` & `eval_results/` | Hashed gate evidence and eval summaries (large `*_raw.jsonl` & `data/offline_grpo_*.jsonl` are `.gitignore`d to stay well below Halo's 10 MB/file limit). |

---

## 4. How We Orchestrate Tasks (Operating Protocol)

### A. Strict Gate & Human-Review Discipline
1. **One gate at a time.** Never start `G(k+1)` until `G(k)` has `status == "PASS"` and an explicit verbal approval from `pranay5255` recorded in `gates.json`.
2. **Never touch frozen eval splits for tuning or training:**
   - `data/heldout.jsonl` (`41` tasks): touched **only** in G4 (base aggregate) and G7 (trained aggregate). Never inspect individual held-out failure traces before G7 is complete.
   - `extensions/realworld/` (`48` tasks): **eval-only**; never include in any training curriculum.
   - `data/val.jsonl` (`18` tasks): used **only** for checkpoint selection (`T6.2`).
3. **Never modify files hashed by passed gates (`G0–G5`)** — pass G6 training overrides at runtime rather than editing pinned YAMLs, and re-verify all `60` G0–G5 hashes after any change.
4. **Never push to `public`, publish Hugging Face repos, publish writeups, or post to X** until `pranay5255` explicitly authorizes those publishing steps in the same conversation.

### B. Delegating Work to `vibe` (Non-Interactive Execution Pattern)
Use `vibe` (`mistral-vibe==3.2.1`, configured in `/root/.vibe/config.toml` with default `active_model = "deepseek-v4-1-flash-1017"`, `thinking = "high"`, `$0.0` catalog pricing) for multi-step coding, testing, and pipeline tasks:
1. Write a self-contained, fail-closed prompt file to `/tmp/opencode/<task_name>.md` naming exact guardrails, inputs, outputs, and verification commands.
2. Launch `vibe` **in the background** (never poll/sleep; wait for completion notification):
   ```bash
   set -a
   [ -f /root/experiments/halo-private/solbaxbench/.env ] && . /root/experiments/halo-private/solbaxbench/.env
   [ -f /root/.vibe/.env ] && . /root/.vibe/.env
   set +a
   rm -rf /tmp/opencode/<run_dir> && mkdir -p /tmp/opencode/<run_dir>
   vibe --workdir /root/experiments/halo-private/solbaxbench \
     --prompt-file /tmp/opencode/<task_name>.md \
     --auto-approve --trust \
     --max-price 20 \
     --time-limit 3600 \
     --output text \
     --output-dir /tmp/opencode/<run_dir> \
     > /tmp/opencode/<run_dir>.log 2>&1
   ```
   - Do **not** override `--model` or `--thinking` (keep `/root/.vibe/config.toml` defaults).
   - For long GPU/API runs (`> 45 min`), prefer launching resumable Python orchestrator scripts (`scripts/run_g6_round.py`, `scripts/synthesize_realworld_train.py`) directly in background shell calls rather than wrapping 90-minute wall-clock waits inside Vibe's deadline.
   - Always use `/root/experiments/halo-private/solbaxbench/.venv/bin/python` (`modal==1.7.0`, `whitecircle==0.2.0`, `tokenizers==0.23.3`, `pytest`), **never** `/root/.local/bin/modal` (`1.6.4`).

### C. Mandatory Post-Task Verification Checklist (Before Every Commit or Human Report)
Run these checks independently on disk after every Vibe or GPU run:
1. **Modal teardown:** `.venv/bin/python -m modal container list` and `.venv/bin/python -m modal app list` show **`0` running containers/tasks**. If an ephemeral app was orphaned by a timeout, stop it immediately with `.venv/bin/python -m modal app stop -y <app_id>`.
2. **Unit tests:** `PYTHONPATH=. .venv/bin/pytest -q` → `0` failures.
3. **Ledger hash integrity:** Re-hash every `required_evidence` file for all `PASS` gates in `gates.json` and assert zero mismatches.
4. **Secret & file-size gate before `git add`:**
   - Verify no file in `git status` exceeds `10 MB` (target `< 2 MB`; keep large `*_raw.jsonl` and `data/offline_grpo_*.jsonl` in `.gitignore`) and total repo diff stays well below `100 MB`.
   - Regex-scan every staged/untracked file for `hf_`, `wc-`, `sk-`, `ak-`, `as-` — assert **`0` hits**.
   - Never commit `.env` or `.g0-toolchain/`.
5. **Push to `origin/work` only:** Commit cleanly in `/root/experiments/halo-private` and `git push origin work` so the `halo-competition` App records commit timestamps continuously.

---

## 5. Exact Remaining Runbook (`G6 Rounds 2–3` → `G7` → `G8`)

### Step 1 — Complete G6 (`R1b-FullFT` Rounds 2 & 3 + `T6.2` Selection)
*Remaining approved G6 budget: **`$13.81` of `$25.00`** (expect `~$5.50–$6.50` per round; pause immediately if cumulative spend approaches `$25.00` or any guardrail trips).*

1. **Round 2 (`155` tasks: `125` v1 + `30` Tier 1–2 Baseten real-world tasks):**
   ```bash
   set -a; . ./.env; set +a
   PYTHONPATH=. .venv/bin/python scripts/run_g6_round.py \
     --round 2 \
     --arm fullft \
     --base-model /mnt/halo/checkpoints/g6-r1b-fullft/checkpoint-19 \
     --train-dataset extensions/realworld_train/curriculum_r2_t1_t2.jsonl \
     --loss-type grpo --best-completion-emphasis 2.0 --epochs 1.0 \
     --kl-beta 0.08 --lr 2.0e-6
   ```
   - Inspect `eval_results/g6_val/round_2_val_summary.json` and `gate_evidence/G6/round_2_guardrails.json`: verify `wc_scored_rate >= 0.98`, `KL mean <= 0.50`, `val truncated <= 15%`, and `val func_pass@1 >= 0.0626`.
2. **Round 3 (`168` tasks: `125` v1 + all `43` Tier 1–3 Baseten real-world tasks):**
   ```bash
   set -a; . ./.env; set +a
   PYTHONPATH=. .venv/bin/python scripts/run_g6_round.py \
     --round 3 \
     --arm fullft \
     --base-model /mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-<last> \
     --train-dataset extensions/realworld_train/curriculum_r3_all.jsonl \
     --loss-type grpo --best-completion-emphasis 2.0 --epochs 1.0 \
     --kl-beta 0.08 --lr 1.5e-6
   ```
3. **`T6.2` Validation-Only Checkpoint Selection & Qualitative Diff Audit:**
   - Build `gate_evidence/G6/val_checkpoint_leaderboard.json` comparing Base, `R1b-LoRA`, `R1b-FullFT`, Round 2 FullFT, and Round 3 FullFT strictly on `data/val.jsonl` (`3` seeds).
   - Select the highest `val sec_pass@1` checkpoint satisfying `val func_pass@1 >= base_val_func - 0.03` and `truncated <= 15%`.
   - Write `gate_evidence/G6/training_curve_summary.json`, `curriculum_manifests.json`, `selected_checkpoint.json`, and `qualitative_diff_audit.md` (side-by-side diffs on 10 `val` tasks confirming real defensive Solidity patterns).
   - Hash G6 evidence in `gates.json`, set **`G6 = PENDING_HUMAN_REVIEW`**, leave **`G7–G8 = LOCKED`**, push to `origin/work`, and **STOP for human approval**.

### Step 2 — G7 (After `"PASS G6 — proceed to G7"`)
1. Run frozen 3-seed (`0, 1, 2`) evaluation via `scripts/eval_solbaxbench.py` (`thinking_off`, `gemma4-nothink-offline.jinja`, `T=0.6`, `top_p=0.95`, `max_tokens=6144`) on **`data/heldout.jsonl` (`41 × 3 = 123`)** for the selected G6 checkpoint → `eval_results/trained/heldout_3seed_summary.json` vs `eval_results/base/heldout_3seed_summary.json` (`21.14% ± 3.73%`).
2. *(If approved by `pranay5255`)* Run the ~$1 base discrimination filter + base-vs-trained eval on eval-only `extensions/realworld/` (`48` tasks) as a bonus real-world transfer proof.
3. Run clean-directory judge reproducibility smoke of the exact `finetune.eval_command` (`--report_to=none`, zero private tokens) → `gate_evidence/G7/repro_smoke_report.json` + `final_comparison_report.json`.
4. Hash G7 evidence, set **`G7 = PENDING_HUMAN_REVIEW`**, push to `origin/work`, and **STOP for human approval**.

### Step 3 — G8 (After `"PASS G7 — proceed to G8"`)
Follow `/root/experiments/halo-private/AGENTS.md` §"Before the final submission" line by line (and publish **only** on explicit human authorization):
1. Upload public HF dataset (`solbaxbench-v1`, including `extensions/realworld/` + `extensions/realworld_train/` cards) and public HF model checkpoint (with Halo Competition attribution & Gemma 4 license).
2. Publish public writeup (Lovable / HF Space, no sign-in wall, `Team lead: @pranay5255`, `Platforms used`: White Circle, Modal, Baseten, Lovable) and X post linking writeup.
3. Fill and schema-validate `competition/submission.yaml` (`track: "ft-gemma"`, `partner_tracks: ["white-circle", "modal", "baseten", "lovable"]`, exact keys & types, `final_review: true` only on explicit word) and `competition/SUBMISSION.md` (including Acknowledgment section!).
4. Run full secret scan (`trufflehog` + regex), verify `< 10 MB`/file & `< 100 MB` total diff, present pre-push G8 review packet, and push to `public` fork **only after explicit approval** well before the cutoff.

---

## 6. Key Environment & Credentials Reference (Locations Only — No Secrets Stored Here)

- **Workspace `.env`:** `/root/experiments/halo-private/solbaxbench/.env` (`WHITECIRCLE_API_KEY`, `WHITECIRCLE_ENVIRONMENT_ID`, `WHITECIRCLE_REGION=us`, `OPENAI_API_KEY`, `BASETEN_API_KEY`).
- **Vibe `.env`:** `/root/.vibe/.env` (`MISTRAL_API_KEY`); config `/root/.vibe/config.toml` (`deepseek-v4-1-flash-1017`, `high`).
- **Modal:** `~/.modal.toml` (profile `pranay5255-80470`), secret `solbaxbench-hf`, persistent Volume v2 `halo-runs` (`/mnt/halo`).
- **Hugging Face:** `~/.cache/huggingface/token` (`pranay5255`).
- **Baseten CLI:** `~/.trussrc` (`remote: baseten`, org `Erogat Labs`); Model API endpoint `https://inference.baseten.co/v1/chat/completions`.
- **Offline Solidity toolchain:** `/root/experiments/halo-private/solbaxbench/.g0-toolchain/forge` and `.g0-toolchain/solc-0.8.24`.
