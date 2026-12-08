# SolBaxBench Goal Prompt — 4-Model Solidity Security Baseline Shootout (Modal 1× H200)

## Objective
Run a fast, reproducible, ultra-low-cost (**~$2–$3 total** on Modal `1× H200`) zero-shot Solidity security baseline comparison across **four candidate Halo Competition post-training models** on **42 non-heldout SolBaxBench tasks**, grade every completion deterministically with Foundry (`scripts/foundry_grader.py`), and publish the full analysis + visual charts in this repository at **`MODEL_SHOOTOUT_REPORT.md`** and **`assets/model_shootout_chart.png`**.

This is a **track-selection & RL-headroom diagnostic**. Do **NOT** touch `data/heldout.jsonl`, do **NOT** modify `gates.json`, and do **NOT** mutate White Circle policies.

---

## Candidate Models (Exact HF IDs & Pinned Revisions — All Verified `gated=False`)

| Slug | Competition Track | Hugging Face Model ID | Pinned Revision | Halo vLLM 0.32.0 Notes |
|---|---|---|---|---|
| `gemma4-26b` | `ft-gemma` | `google/gemma-4-26B-A4B-it` | `4d7ae4984b7db7de8f8457170b3f1a419ee76d52` | MoE (26B / 4B active). Use standard instruct chat template (`--reasoning-parser gemma4` if serving, or strip thinking tags cleanly before `<CODE>` extraction). |
| `gpt-oss-20b` | `ft-gpt-oss` | `unsloth/gpt-oss-20b-BF16` | `5a6fe4c0c1` *(resolve full 40-char SHA at runtime)* | MoE (20B / 3.6B active). Use Halo's baked `/opt/gpt_oss_reasoning_parser.py` (`--reasoning-parser openai_gptoss`) or extract final assistant channel before `<CODE>` extraction. |
| `devstral-24b` | `ft-mistral` | `mistralai/Devstral-Small-2-24B-Instruct-2512` | `d9ff3a2e07` *(resolve full 40-char SHA at runtime)* | Dense Mistral3 coding model (24B). Pass `--max-model-len 8192` and `--config-format mistral` (or `--config-format hf --load-format hf --tokenizer-mode hf` if no `params.json`). |
| `muse-glimmer-30b` | `ft-meta` | `meta-models/Muse-Glimmer-30B` | `1297fd7dfeac4598948a5d15886968435c81c2b7` | Dense VLM (30B). Pass `--reasoning-parser muse_glimmer` and Halo's `/workspace/jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja` (or strip `<|start|>assistant to=self...<|eom|><|start|>assistant to=user`). |

---

## Strict Rules & Guardrails
1. **ZERO Held-Out Leakage:** NEVER read or evaluate `data/heldout.jsonl` or any of the 6 held-out archetypes. Assert `heldout_tasks_used == 0` in code and in the output JSON/report.
2. **Exact Evaluation Slice (42 Non-Heldout Tasks × 1 Seed = 42 Completions / Model, 168 Total):**
   - **24 stratified tasks from `data/train.jsonl`**: deterministically selected (seed `42`) to cover **all 18 train archetypes** and **all 12 security policy classes** (at least 2 tasks per policy class where available).
   - **All 18 tasks from `data/val.jsonl`** (covering both validation archetypes).
   - Save the frozen 42-task manifest to `eval_results/shootout/shootout_tasks.jsonl` so every model sees the exact same prompts in the exact same order.
3. **Fair, Identical Sampling Across All 4 Models:**
   - Single-turn generation (`1 prompt -> 1 complete Solidity contract in <CODE>...</CODE>`).
   - `temperature = 0.6`, `top_p = 0.95`, `seed = 0`, `max_tokens = 4096` (if a model emits reasoning tokens before `<CODE>...</CODE>`, use `max_tokens = 6144` so reasoning does not truncate the Solidity code, and record mean prompt/reasoning/code token counts!).
   - Extract Solidity strictly via `scripts/foundry_grader.py`'s `<CODE>...</CODE>` extractor (also log fallback markdown-fence rate as a separate diagnostic without inflating official `<CODE>` compliance).
4. **Cost Cap & Clean Teardown:**
   - Use **Modal** profile `pranay5255-80470`, existing Modal secret **`solbaxbench-hf`** (provides `HF_TOKEN`), and persistent Modal Volume v2 **`halo-runs`** (`create_if_missing=True, version=2`, mounted at `/mnt/halo` with `HF_HOME=/mnt/halo/hf` so weights stay cached for G4–G7!).
   - Use **`gpu="H200"`** (`$4.99/hr`, per-second billing) with Halo's prebuilt **`public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0`** image (per `/root/experiments/halo-private/human-docs/modal.md` §"Serving with vLLM": `.entrypoint([])`, install matching `modal==<local_version>` into the image while preserving Halo's `PYTHONPATH`, set `VLLM_SERVER_DEV_MODE=0`).
   - Run **one model per Modal function call** (e.g., `run_model_shootout.remote(model_cfg, prompts)` with `timeout=25*60`), running local `vllm serve` (or offline `vllm.LLM`) inside the container, polling `/health` until ready, generating all 42 completions concurrently in ~2–3 minutes, committing the Volume, returning the completions, and **immediately exiting so the GPU stops billing to the exact second**.
   - Hard wall-clock / cost guard: abort any single model if startup + generation exceeds 20 minutes. Record exact GPU-seconds and estimated `$` cost (`gpu_seconds * 0.001386`) per model.
5. **No Secrets Anywhere:** Never print or write `HF_TOKEN`, `MODAL_TOKEN_*`, or API keys to logs, JSON, or Markdown.

---

## Step-by-Step Execution Plan

### Step 1 — Freeze the 42-Task Non-Heldout Shootout Slice
- Write `scripts/build_shootout_slice.py` (or embed in `scripts/run_model_shootout.py`) to build `eval_results/shootout/shootout_tasks.jsonl`:
  - 24 stratified prompts from `data/train.jsonl` covering all 18 train archetypes and all 12 `security_policy_names` from `splits/archetype_split.json`.
  - All 18 prompts from `data/val.jsonl`.
  - Assert zero overlap with `data/heldout.jsonl`.

### Step 2 — Run Batched bf16 vLLM Inference on Modal `1× H200` (`scripts/modal_model_shootout.py`)
- Implement `scripts/modal_model_shootout.py` using `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` on `gpu="H200"`, `secrets=[modal.Secret.from_name("solbaxbench-hf")]`, `volumes={"/mnt/halo": volume}`.
- For each of the 4 models:
  - Start local `vllm serve` inside the container (with that model's exact Halo flags and reasoning parser) OR run offline `vllm.LLM`, send all 42 prompts with concurrency=16, capture raw response, parsed `content` + `reasoning_content` (if any), finish reason, token counts, and wall-clock seconds.
  - Save raw generations locally to `eval_results/shootout/<slug>_raw.jsonl`.
  - If any model fails to boot on vLLM 0.32.0 due to a known engine quirk, diagnose the exact flag from `/root/experiments/halo-private/agent-docs/infrastructure/rollout-servers.md`, fix once, and retry (max 1 retry per model).

### Step 3 — Deterministic Local Foundry Grading (`$0` GPU)
- Grade all `4 × 42 = 168` completions locally using `scripts/foundry_grader.py` (`E1`–`E6`: format, `solc 0.8.24` compile, required ABI subset, `Functional.t.sol`, `SecurityProperties.t.sol`, flake-free isolation).
- Also run a lightweight **optional White Circle diagnostic** (only if within quota, or skip if not needed — **Foundry is the primary ground-truth metric**).
- Save per-sample graded JSONL to `eval_results/shootout/<slug>_graded.jsonl` and aggregated summary to `eval_results/shootout/shootout_summary.json` with:
  - Overall metrics per model:
    - `format_ok_rate` (valid `<CODE>...</CODE>`)
    - `compile_rate`
    - `abi_ok_rate`
    - `func_pass@1`
    - `sec_pass@1` (**primary security + functionality metric**)
    - `sec_given_func` (`sec_pass@1 / func_pass@1` — conditional security rate when functional!)
    - **`rl_headroom`** (`func_pass@1 - sec_pass@1` — contracts that already compile & pass functional tests but fail security properties; **this is the prime signal for security RL!**)
    - `invalid_episode_count`, `truncation_rate`, `mean_output_tokens`, `gpu_seconds`, `est_modal_cost_usd`
  - Breakdown by split (`train_24` vs `val_18`).
  - Breakdown by **all 12 vulnerability classes** (`sec_pass@1` and `func_pass@1` per model × policy class).
  - Breakdown by **failure taxonomy** (`format_fail`, `compile_fail`, `abi_mismatch`, `suite_compile_error`, `func_fail`, `sec_fail_given_func`, `sec_pass`).

### Step 4 — Generate Publication-Grade Charts (`assets/model_shootout_chart.png`)
- Write `scripts/plot_model_shootout.py` using `matplotlib` (install into `.venv` if missing, headless `Agg` backend, 300 DPI, clean modern typography, colorblind-safe palette, zero overlapping labels) to produce **`assets/model_shootout_chart.png`** (a crisp 2-panel figure):
  1. **Panel A (Top / Left) — End-to-End Solidity Pipeline Funnel by Model:**
     - Grouped bar chart across the 4 models showing `Compile %`, `ABI OK %`, `Func Pass@1 %`, and **`Secure Pass@1 %`** with exact numeric percentage labels above every bar AND a visual callout bracket highlighting **RL Security Headroom (`Func - Sec`)** for each model.
  2. **Panel B (Bottom / Right) — Per-Vulnerability-Class Security Heatmap (`12 Classes × 4 Models`):**
     - Annotated heatmap showing `sec_pass@1` (e.g., `2/3 (67%)`) per vulnerability class across all 4 models so it is immediately obvious which vulnerability classes each model already handles vs. where each model is vulnerable.
- Optionally save a companion failure-taxonomy stacked horizontal bar chart (`assets/model_shootout_failures.png`) and embed both cleanly!
- Visually inspect the generated PNG(s) with the `read` tool to verify crisp layout and zero text clipping before finalizing.

### Step 5 — Write `MODEL_SHOOTOUT_REPORT.md` at Repo Root
Save a clear, concise, data-driven report at **`MODEL_SHOOTOUT_REPORT.md`** containing:
1. **TL;DR & Track Recommendation** (ranking all 4 models by `sec_pass@1`, `func_pass@1`, **RL Security Headroom**, Halo GRPO compatibility, and competition track crowding from `ft-gemma` / `ft-gpt-oss` / `ft-mistral` / `ft-meta`).
2. **Embedded Visual Charts** (`![4-Model Solidity Security Shootout](assets/model_shootout_chart.png)` + `assets/model_shootout_failures.png`) **AND** a compact inline **Markdown / Unicode bar chart** right inside the `.md` so the comparison reads cleanly even in plain-text/terminal viewers.
3. **Headline Comparison Table** (all metrics, tokens, runtime, exact Modal `$` cost).
4. **Per-Vulnerability-Class Breakdown Table** (all 12 classes × 4 models).
5. **Failure Taxonomy & Qualitative Insights** (2–3 concrete examples of how models differ on real contracts — e.g., CEI reentrancy, rounding, share inflation, access control — strictly from the 42 non-heldout tasks).
6. **Reproducibility & Audit Footer** (exact command, pinned model SHAs, `eval_results/shootout/shootout_summary.json` SHA-256, `heldout_tasks_used: 0`, and exact Modal spend receipt).

---

## Acceptance Criteria (Verify Before Stopping)
- [ ] `eval_results/shootout/shootout_tasks.jsonl` has exactly `42` rows (`24 train` + `18 val`) and `0` overlap with `data/heldout.jsonl`.
- [ ] All 4 models ran on Modal `1× H200` (exact bf16, pinned revisions) and all `168` completions were graded deterministically by Foundry with `invalid_episode_count == 0` (or every invalid episode explicitly explained).
- [ ] `assets/model_shootout_chart.png` exists, is visually verified with zero clipping, and is embedded in `MODEL_SHOOTOUT_REPORT.md`.
- [ ] `MODEL_SHOOTOUT_REPORT.md` contains the headline table, inline text/bar chart, 12-class breakdown, RL headroom recommendation, and exact Modal cost receipt.
- [ ] `gates.json`, `policies/solidity_policies.json`, White Circle, and `data/heldout.jsonl` remain completely untouched (`G3` stays `PENDING_HUMAN_REVIEW`, `G4` stays `LOCKED`).

---

## Verified Local Runtime Notes (Avoid Trial-and-Error!)
- **Python & Modal CLI:** Use `/root/experiments/erogat-short/.venv/bin/python -m modal run ...` (has **`modal==1.7.0`** and **`openai==3.65.0`** installed — matches Halo `modal.md`'s validated `modal==1.7.0` pin; do NOT use `/root/.local/bin/modal` which is `1.6.4`). Install `matplotlib` into `.venv` via `uv pip install --python /root/experiments/erogat-short/.venv/bin/python matplotlib` for chart rendering.
- **Modal Auth & Secret:** Profile `pranay5255-80470` (`~/.modal.toml`) is already authenticated, and secret `solbaxbench-hf` already exists on Modal.
- **Muse Glimmer Jinja template:** Mount `/root/experiments/halo-private/jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja` into the Modal image via `.add_local_file(..., "/opt/templates/muse-glimmer-reasoning-effort.jinja")` rather than assuming `/workspace/jinja-templates/` exists inside `halo:vllm-0.32.0-1.3.0`.
- **vLLM Image Recipe (from `/root/experiments/halo-private/human-docs/modal.md`):**
  ```python
  vllm_image = (
      modal.Image.from_registry("public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0")
      .entrypoint([])
      .run_commands(f"python3 -m pip install --no-cache-dir 'modal=={modal.__version__}'")
      .env({
          "VLLM_SERVER_DEV_MODE": "0",
          "HF_HOME": "/mnt/halo/hf",
          "HF_HUB_CACHE": "/mnt/halo/hf/hub",
      })
      .add_local_file(
          "/root/experiments/halo-private/jinja-templates/muse-glimmer/muse-glimmer-reasoning-effort.jinja",
          "/opt/templates/muse-glimmer-reasoning-effort.jinja",
      )
  )
  ```
  *(Preserve the image's `PYTHONPATH` so Halo's vLLM patches load cleanly!)*
- **Parallelism tip for speed & cost:** Launching the 4 models in parallel (or sequentially with `modal.Volume.commit()`) works cleanly — sequential or `max_concurrency=2` avoids Hugging Face download throttling on the same shared Modal Volume v2, and keeps peak GPU concurrency small (`<= 2` H200s at once, total billed GPU time still ~25–35 min = ~$2–$3).
- **Important:** Do NOT run `vllm serve` as a persistent deployed Modal web endpoint; run `vllm serve` as a subprocess *inside* the Modal function, wait for `http://127.0.0.1:8000/health` (200 OK), send all 42 `/v1/chat/completions` requests locally over `127.0.0.1:8000` with `asyncio`/`ThreadPoolExecutor(max_workers=16)`, terminate the subprocess, `volume.commit()`, and return the results so the container exits immediately!
- **Per-model vLLM flags check:**
  - `gemma4-26b`: `vllm serve google/gemma-4-26B-A4B-it --revision 4d7ae4984b7db7de8f8457170b3f1a419ee76d52 --port 8000 --dtype bfloat16 --max-model-len 12288 --reasoning-parser gemma4 --enable-prefix-caching`
  - `gpt-oss-20b`: `vllm serve unsloth/gpt-oss-20b-BF16 --port 8000 --dtype bfloat16 --max-model-len 12288 --reasoning-parser-plugin /opt/gpt_oss_reasoning_parser.py --reasoning-parser openai_gptoss --enable-prefix-caching` (verify `/opt/gpt_oss_reasoning_parser.py` exists in the container first; fall back cleanly if path differs)
  - `devstral-24b`: `vllm serve mistralai/Devstral-Small-2-24B-Instruct-2512 --port 8000 --dtype bfloat16 --max-model-len 8192 --config-format mistral --enable-prefix-caching` (if `--config-format mistral` fails because no `params.json`, retry with `--config-format hf --load-format hf --tokenizer-mode hf`)
  - `muse-glimmer-30b`: `vllm serve meta-models/Muse-Glimmer-30B --revision 1297fd7dfeac4598948a5d15886968435c81c2b7 --port 8000 --dtype bfloat16 --max-model-len 12288 --reasoning-parser muse_glimmer --chat-template /opt/templates/muse-glimmer-reasoning-effort.jinja --enable-prefix-caching`
- **Important Foundry grading note:** Check `scripts/foundry_grader.py` to see its exact function/CLI signature and extract Solidity from `message.content` (NOT `reasoning_content`!). If a model leaves reasoning tags inline in `content`, strip only well-known reasoning blocks before searching for `<CODE>...</CODE>`, and log both strict `<CODE>` extraction and fallback markdown-fence rate transparently.

