# SolBaxBench: Teaching Open-Weight Models to Write Exploit-Resistant Solidity (Gemma 4 MoE vs. Muse-Glimmer-30B Dense)

**Team lead:** `@pranay5255`  
**Tracks:** `ft-gemma` (`google/gemma-4-26B-A4B-it`) · `ft-meta` (`meta-models/Muse-Glimmer-30B`)  
**Partner Tracks:** `white-circle` · `modal` · `baseten` · `openrouter`  
**X Post & Full X Article:** [Results Thread](https://x.com/pranay5255/status/2132093371321872737) · [Full X Article](https://x.com/pranay5255/status/2132092337920860439) · [Open-Source Links Reply](https://x.com/pranay5255/status/2132093375478149574)  
**Benchmark & Eval Suite:** [`pranay5255/SolBaxBench`](https://huggingface.co/datasets/pranay5255/SolBaxBench) · **RL Training Sets:** [`pranay5255/solbaxbench-rl-training`](https://huggingface.co/datasets/pranay5255/solbaxbench-rl-training) · **5-Harness Trajectories:** [`pranay5255/solbaxbench-trajectories`](https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories)

---

The White Circle folks were kind enough to provide generous amounts of credits for a wide set of post-training experiments.

We begin with Google's **Gemma 4 26B-A4B** MoE model, and then run the exact same post-training pipeline on **Muse-Glimmer-30B** to inspect how KL divergence, loss, and hindsight self-distillation behave during post-training on **MoE vs. Dense** models.

We start with a new evaluation suite we built inspired by [BaxBench](https://github.com/LogicStar/BaxBench)—except instead of Python backend services, we evaluate **Solidity smart contracts**.

---

## 1. SolBaxBench: What It Is and How We Built It

The original BaxBench task asks an LLM to write secure backend code inside `<CODE>...</CODE>` tags—for example, an API service for JWT authentication. In **SolBaxBench**, each task asks for one self-contained Solidity `^0.8.24` smart contract given a neutral functional specification and an exact Solidity interface (`./IContract.sol`) with **zero security hints**, no vulnerability names, no inline assembly, and no external library imports beyond `./IContract.sol`.

To ensure a task tests real security rather than syntax trivia, every package ships with **two** reference contracts (`ReferenceSecure.sol` and a minimally buggy twin `ReferenceControl.sol`, differing by a median of just **4 lines** on the real-world set) and **two** separate offline Foundry (`forge` + `solc 0.8.24`) test suites (`Functional.t.sol` and `SecurityProperties.t.sol`):
- `ReferenceSecure.sol` must pass both `Functional.t.sol` and `SecurityProperties.t.sol`.
- `ReferenceControl.sol` must pass `Functional.t.sol` (functionally working) and **fail** `SecurityProperties.t.sol` (exploitable).
- Four anti-cheat stubs (`empty`, `always_revert`, `comment_only`, `missing_fn`) must fail cleanly, and a prompt linter enforces zero leaked security keywords.

We used multiple frontier models for generation diversity from the credits graciously provided by `@whitecircle` and partners:
- **Baseten (`Kimi-K3.1-Pro`):** `21` tasks
- **Baseten (`GLM-5.4`):** `22` tasks
- **OpenAI (`GPT-6.1-terra` and `GPT-5.4`):** `129` tasks (`88` + `41`)
- **Mistral (`Mistral Large 4` and `DeepSeek-V4.1-Flash`):** `103` tasks (`90` + `13`, including all `48` real-world held-out tasks)

Our diversity of real-world vulnerabilities was inspired by the security researchers and public repositories that have shaped smart-contract auditing—`@pashov`, `@ManInBlackie`, `@0xDeployer`, `@shafu0x`, and `@TomWade`.

Good synthetic evaluations are hard, and you have to be ruthless about failure modes:
- **Failure mode 1 (stubby first pass):** Our first `45` generated tasks passed every automated check—until an independent audit (`critic.md`) caught that `0/45` used `payable`, `.call`, ERC20 transfers, or signatures, and their vulnerable controls were faked with dummy `% 2` getter bugs. We threw all `45` out, rebuilt `184` realistic v1 tasks, and ran a second adversarial audit (`critic_g2_deep.md`) before spending a dollar on GPUs.
- **Failure mode 2 ("working" was already safe on easy synthetic tasks):** Base model evaluation then revealed that across `10` of `12` v1 classes, base Gemma 4 wrote zero functionally working yet exploitable contracts (`15/18` insecure-but-working outputs were reentrancy).

To separate *working* from *safe*, we added two real-world corpora spanning increasing complexity from **2016 to 2024**:
- **17 Tiered DeFi Training Families (`43` tasks via Baseten `GLM-5.4` and `Kimi-K3.1-Pro`):** escalating across three structural difficulty tiers—from one exploit surface (Tier 1), to coupled 4–6 variable state machines (Tier 2), to dual security invariants inside one contract (Tier 3)—covering modern primitives like ERC-4337 paymasters and session accounts, ERC-4626 fee vaults, Permit2 bitmap escrows, LST withdrawal queues, rate-limited bridges, restaking slashing, and perpetual funding engines.
- **18 Real-World Mainnet-Incident Held-Out Families (`48` tasks via `mistral-large-4-0`):** original single-contract re-creations modeled after public exploits from 2016 to 2024—The DAO, Parity, BeautyChain, Lendf.Me, bZx, Harvest, Opyn, SushiSwap MISO, Balancer STA, Cream, Rari Fuse, Beanstalk, Nomad, Qubit, Multichain, Hundred, dForce, King of the Ether, Meebits/Fomo3D, ETH/ETC replay, and Sonne—with zero incident source code copied.

We merged all corpora into **275 gold-gated tasks across 61 pairwise-disjoint contract families** (`0.0%` flake across 20 stratified repeats, `0` cross-split exact duplicates, max cross-split 5-shingle Jaccard `0.586 <= 0.70`), split strictly by contract family with all `12/12` vulnerability classes present in every split:
- **Train:** `33` families / `184` tasks
- **Validation:** `10` families / `43` tasks (`129` 3-seed evals — checkpoint selection only)
- **Held-out (Test):** `18` strictly untouched real-world mainnet-incident families / `48` tasks (`144` 3-seed evals — never seen in training, policy calibration, or model selection)

---

## 2. Tiered Metrics & The 4-Rung GRPO Reward

For GRPO training, we enforce a strict **Security Firewall** (`SecurityProperties.t.sol` and `ReferenceSecure.sol` never enter training) and score rollouts across **4 incremental rungs**:
- **Rung 1 (`0.00`):** Truncated at the token cap, malformed `<CODE>...</CODE>` tags, or forbidden inline assembly.
- **Rung 2 (`0.25`):** Compiles cleanly with `solc == 0.8.24` and matches the required ABI subset in `./IContract.sol`.
- **Rung 3 (`0.25 → 0.75`):** Partial functional credit proportional to tests passed in `Functional.t.sol` (`0.25 + 0.50 × func_passed / func_total`).
- **Rung 4 (`up to 2.00`):** Gated White Circle security credit: `+ 1.25 × gate × security_score`, where `gate = func_passed / func_total` (zero if the contract does not compile, match ABI, and pass at least one functional test).

At evaluation time, offline Foundry (`forge test --offline`, `solc 0.8.24`) grades every completion through the same funnel and reports **Functional Pass Rate** (passes `Functional.t.sol`), **Functional & Secure Pass Rate** (`sec_pass@1`: passes both `Functional.t.sol` and `SecurityProperties.t.sol`), and the **Working-vs-Secure Gap**. Our **17 White Circle policies** (`12` security, `4` quality, `1` repetition) not only score rollouts during GRPO, but also provide per-policy remediation signal for self-distillation below.

---

## 3. Pre-Flight Checks Before Starting GRPO

Before running full GRPO training, three quick sanity checks caught hidden failure modes in our setup:
1. **Constructor type mismatches (`solc 0.8.24`):** Our Rung 2 ABI check verifies interface functions in `./IContract.sol`, not the constructor. In `solc 0.8.24`, passing an interface mock (like `IERC20`) into `constructor(address)`—or the reverse—breaks test-suite compilation even when the contract itself compiles cleanly. Across our 184 core tasks, `73` (`39.7%`) take no non-literal constructor arguments, `102` (`55.4%`) expect `address(...)`, and **`9` (`4.9%`)** pass interface-typed mocks (`docs/SUITE_COMPILE_AUDIT.md`). We track these test-suite compile mismatches separately so a constructor-type ambiguity is never miscounted as a logic failure.
2. **Inference vs. training template parity:** A `$0.40` smoke run caught a chat-template mismatch where the trainer inserted an empty thinking block that rollout generation never produced. Locking a shared non-thinking template (`gemma4-nothink-offline.jinja`) gave `100%` exact token alignment between rollout sampling and gradient updates.
3. **Why Rung 4 must be gated on Rung 3:** Without the functional gate, White Circle security scores had a **`-0.056` correlation** with real Foundry security pass rates because **`89.7%` of broken or empty contracts triggered zero vulnerability rules** and scored near maximum. Gating White Circle credit on `Functional.t.sol` flipped correlation to **`+0.717`**—and White Circle alone still correlated **`+0.354`** with Foundry security even among contracts that already passed every functional test.

![Pre-flight checks: constructor type audit and functional gating of White Circle rewards](assets/article_fig1_preflight_audits.png)

---

## 4. Why Full Fine-Tuning + GRPO Beat LoRA + DAPO

Our first RL attempt used **LoRA with DAPO for 2 epochs**. Training loss looked clean, yet validation collapsed: **`32/54` validation completions hit the 6k token cap** and functional-and-secure pass rate stayed flat at **`9.3%`** (identical to Base).

To isolate whether the failure came from the loss or from LoRA's capacity on a 26B MoE model, we re-ran training on the **exact same 648 saved completions** (`74` prompt groups) using **GRPO for 1 epoch**, comparing LoRA directly against Full Fine-Tuning:
- **LoRA + GRPO (1 epoch)** eliminated the token-cap collapse (`0/54` capped) and doubled validation secure pass rate (`9.3% → 18.5%`).
- **Full Fine-Tuning + GRPO (1 epoch)** on the exact same completions **doubled LoRA again and quadrupled Base** (`9.3% → 37.0%` secure, `57.4%` compile, `38.9%` functional, only `2/54` capped).

Updating both attention and MoE expert weights directly gave Gemma 4 the plasticity LoRA could not match, so we locked in **Full Fine-Tuning + GRPO** for the main pipeline.

![LoRA vs. Full Fine-Tuning on identical cached rollouts](assets/article_fig2_lora_vs_fullft.png)

---

## 5. Experimental Setup: How White Circle's 17 Policies Drive Both GRPO and Self-Distillation

Our training pipeline runs in **two stages** behind a strict **Security Firewall**—hidden exploit tests (`SecurityProperties.t.sol`) and all `48` real-world held-out tasks never touch training rewards or feedback. White Circle's **17 policies** (`12` security, `4` quality, `1` repetition) play a different role in each stage:
- **Stage 1 (3 Rounds of FullFT Offline GRPO):** White Circle produces a **scalar security score** gated by Rung 3 (`Functional.t.sol`), lifting held-out secure pass rate monotonically from **`13.2% → 27.1%` (`2.05×` Base)**.
- **Stage 2 (Self-Distillation from Round 3):** Scalar rewards tell a model *that* a contract failed, not *how* to fix it. Using Round 3's saved rollouts, we compared three ways of distilling the model into itself via our backwards-compatible 2-flag Halo patch (`sft_loss_weight`, `sdpg_teacher_source="reference"`, verified with `80/80` container CPU tests):
  1. **Stock SDPG (no White Circle failure signal):** Because stock Halo SDPG applies hard-label cross-entropy (`w_sft = 1`), it cannot train on failing or policy-flagged code without memorizing bugs. Restricted to just `375` already-clean passes across `80/184` easier tasks, it **degraded performance by `-5.6 pp`** on held-out (`27.1% → 21.5%`).
  2. **SDPO + White Circle `"Do instead"` rules (no KL limit):** Turning off hard-label imitation (`w_sft = 0`) lets us distill across **all `660` rows (`184/184` tasks)** by showing a frozen Round-3 teacher the exact White Circle policy rules triggered plus `solc`/`Functional.t.sol` errors. Without a KL constraint, validation jumped (`38.0% → 45.0%`), **but held-out drifted down to `22.9%`**.
  3. **SDPO + White Circle `"Do instead"` rules (+ KL limit `α = 0.05`):** Keeping the exact same `660` rows and White Circle remediation teacher while adding a light KL limit back to the already-loaded Round-3 teacher (zero extra VRAM) preserved broad Solidity fluency and pushed **real-world held-out to `28.5%` (`2.16×` Base)**—while cutting the exploitable share of working contracts from `32.6%` (Base) down to `21.2%`.

![Experimental setup flowchart: how White Circle policies power GRPO and self-distillation](assets/article_fig3_whitecircle_pipeline.png)

---

## 6. Gemma 4 Training Progression & Working-vs-Secure Gap

Plotting validation (`10` families, `43` tasks) alongside the untouched real-world held-out set (`18` families, `48` tasks) shows the full progression in one curve:
- **Stage 1 (GRPO Rounds 1 → 3)** climbs steadily on both splits—validation rises **`18.6% → 24.0% → 36.4% → 38.0%`**, and real-world held-out doubles **`13.2% → 18.1% → 21.5% → 27.1%`**.
- **Stage 2 (Self-Distillation from Round 3)** splits sharply by method: **SDPG** drops on both validation (`33.3%`) and held-out (`21.5%`); **SDPO without a KL limit** climbs on validation (`45.0%`) but drifts on unseen mainnet exploits (`22.9%`); **KL-limited SDPO + White Circle** is the only distillation run that improves **both** validation (`46.5%`, tightest variance `±2.3%`) and unseen real-world exploits (**`28.5%`, `+15.3 pp` / `2.16×` Base**).

![Training progression across 3 GRPO rounds and self-distillation attempts](assets/article_fig4_grpo_to_distillation.png)

Looking at **functional pass rate** alongside **functional-and-secure pass rate** across all 8 Gemma 4 checkpoints on the 48 real-world held-out tasks isolates the exact security gap SolBaxBench measures (the gray overhang is working contracts that remain exploitable):
- **Base Gemma 4:** `19.4%` functional vs. `13.2%` secure (`6.3 pp` gap — roughly 1 in 3 working contracts is exploitable).
- **GRPO Round 3:** raises functional pass rate to `36.8%` and secure pass rate to `27.1%` (`9.7 pp` gap).
- **SDPG (`21.5% / 31.9%`), Unconstrained SDPO (`22.9% / 32.6%`), and a 50/50 SDPO Merge (`22.9% / 34.0%`)** all widen the exploitable overhang (`9.7` to `11.1 pp`).
- **KL-Constrained SDPO + White Circle** achieves the highest secure pass rate (**`28.5%`**) at `36.1%` functional—shrinking the exploitable overhang to **`7.6 pp`** so **`78.8%` of its working contracts pass every hidden exploit test** (up from `67.4%` on Base and `73.5%` on GRPO Round 3), improving `10/18` unseen mainnet exploit families.

![Working vs. secure pass rate gap across all 8 checkpoints on real-world held-out tasks](assets/article_fig5_working_vs_secure.png)

---

## 7. Running the Same Pipeline on Muse-Glimmer-30B (Dense vs. MoE)

Next, we ran the exact same SolBaxBench pipeline—identical `184` train prompts, identical 4-rung gated White Circle reward, identical `10`-family validation and `18`-family real-world held-out splits—on **`meta-models/Muse-Glimmer-30B`**, a 29.8B **dense** reasoning model.

Setting reasoning effort to `low` with a matched offline template (`muse-glimmer-low-offline.jinja`) cut Muse-Glimmer's truncation from `52.4%` down to `0.0%`, giving a much stronger starting baseline (`60.5%` validation / `31.2%` held-out vs. Gemma's `18.6%` / `13.2%`). Plotting both models together on identical axes reveals two contrasting trajectories:
- **Stage 1 (FullFT GRPO):** Gemma 4 climbed steadily across all three rounds (`13.2% → 18.1% → 21.5% → 27.1%`). Muse-Glimmer dipped in Round 1 (`31.2% → 25.7%`) under an early KL transient at `lr = 6e-7`, then rebounded sharply in Round 2 at `lr = 5e-7` to **`62.0%` validation and `38.2%` real-world held-out** (`+6.9 pp` secure, `+8.3 pp` functional `36.1% → 44.4%`), closing **one-third (`33.3%`) of the gap to frontier `muse-spark-1.3` (`52.1%`)**.
- **Stage 2 (Self-Distillation):** The exact same KL-limited White Circle SDPO recipe produced **opposite signs** on the two models: it pushed **Gemma 4 up** (`27.1% → 28.5%` held-out), while pulling **Muse-Glimmer down** from Round 2 (`38.2% → 32.6%` post-GRPO SDPO; `30.6%` direct SDPO from Base, even though direct SDPO reached the highest compile rate of any model at `83.3%`).

![Gemma 4 26B-A4B (MoE) vs. Muse-Glimmer-30B (Dense): GRPO and self-distillation plotted together](assets/article_fig6_gemma_vs_muse_progression.png)

---

## 8. Dense vs. MoE Post-Training Insights

Putting both models' per-step logs side by side explains *why* the identical recipe behaved so differently on a dense reasoning model versus a sparse non-thinking MoE:

1. **Dense 30B has `36×` higher GRPO KL sensitivity than sparse MoE 26B-A4B (Panel A).** At `lr = 2.0e-6`—the exact learning rate where Gemma 4 stayed rock-steady (`max positive KL = 0.142` nats)—Dense Muse-Glimmer-30B spiked **`36×` higher to `5.55` nats** (`grad_norm = 260`). Because a dense model updates all `29.8B` weights on every token while Gemma 4 routes each token through only `4B` active parameters, dense FullFT requires roughly a **`4×` smaller RL learning rate (`5.0e-7`)** to stay inside the same stable KL band (`≤ 0.164` nats) and deliver clean held-out gains.
2. **Hindsight-Reasoning Mismatch breaks naive full-turn SDPO on thinking models (Panel B).** On non-thinking Gemma 4, every output token is final Solidity code: showing the frozen teacher White Circle's `"Do instead"` rules keeps `sft_loss` completely flat (`0.052 → 0.058`) and `reference_kl ≤ 0.005`, translating cleanly into `+1.4 pp` held-out and `+5.2 pp` security-given-functionality. On reasoning-enabled Muse-Glimmer-30B, the model writes internal chain-of-thought tokens (`to=self`) before `<CODE>`. When a hindsight teacher that *already knows the critique* scores those pre-critique exploratory reasoning tokens, it assigns them much lower probability—nearly **doubling `sft_loss` (`0.114 → 0.222`)** and driving `15–26×` higher `reference_kl` (`0.077–0.139`). That mismatch degrades reasoning quality even with a KL leash, pointing cleanly to **Answer-Only SDPO masking** (distilling only on final code tokens, never on scratchpad reasoning tokens) as the fix for reasoning models.
3. **Two complementary wins on the same untouched exploits.** Gemma 4 26B-A4B (MoE) delivered the largest relative security jump (**`2.16×` Base**, `13.2% → 28.5%`, shrinking exploitable working contracts from `32.6% → 21.2%` via GRPO + KL-limited White Circle SDPO), while Muse-Glimmer-30B (Dense) reached the highest absolute open-weight security score (**`38.2%`**, `44.4%` functional, `86.1%` of working contracts secure) via low-LR FullFT GRPO alone.

![Dense vs. MoE post-training findings: 36x GRPO KL sensitivity and Hindsight-Reasoning Mismatch in SDPO](assets/article_fig7_dense_vs_moe_insights.png)

---

## 9. How to Reproduce

Both tracks evaluate offline (`forge test --offline`, `solc 0.8.24`, `--report_to=none`, zero private tokens, ~7–8 minutes on `1× H200`):

```bash
# ft-gemma (Primary: Anchored White Circle Multi-Set SDPO — 28.47% real-world held-out)
python solbaxbench/scripts/judge_eval_solbaxbench.py \
  --model pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored \
  --base-url http://127.0.0.1:8000 \
  --dataset solbaxbench/data/final/heldout.jsonl \
  --tasks-root solbaxbench/extensions/realworld/tasks \
  --seeds 0,1,2 \
  --output-dir /tmp/solbaxbench_judge_run \
  --report_to=none

# ft-meta (Primary: 2-Round Low-LR FullFT GRPO — 38.19% real-world held-out)
python solbaxbench/scripts/judge_eval_solbaxbench.py \
  --model pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2 \
  --base-url http://127.0.0.1:8000 \
  --dataset solbaxbench/data/final/heldout.jsonl \
  --tasks-root solbaxbench/extensions/realworld/tasks \
  --seeds 0,1,2 \
  --output-dir /tmp/solbaxbench_judge_run \
  --report_to=none
```

---

## 10. Platforms Used

| Platform | What Ran There | Volume / Spend | Why |
|---|---|---|---|
| **White Circle** (`halo-grpo`, 17 active policies) | Policy calibration (`G3`/`FG3`), Rung-4 GRPO reward scoring, and per-policy `"Do instead"` remediation extraction for Multi-Set SDPO across both `ft-gemma` and `ft-meta`. | `~10.5k` Final Gemma Cycle API events (`8.5 events/s`, persistent cache, `0` HTTP 429s) + Meta Cycle policy lookups. | Provided independent security, quality, and repetition supervision without exposing hidden Foundry exploit tests. |
| **Modal** (`H200:4`, `B200:4`, `B200:8`, 4-way `1× H200` vLLM, CPU uploads) | 4-model shootout, Gemma 4 Final Cycle (`FG4`–`FG8`), Muse-Glimmer-30B Meta Cycle (`MG4`–`MG8`), `AutoModel` reload verification, and direct 10 Gbps HF uploads. | **`$40.21`** Gemma Final Cycle + **`$41.69`** Meta Cycle (`$50.78` Cycle 1 exploration). | 4-way sharded `1× H200` rollouts cut wall-time 4×; `H200:4` / `B200:4` / `B200:8` ran FullFT 26B MoE and 30B Dense GRPO & SDPO cleanly. |
| **Baseten** (`zai-org/GLM-5.4`, `moonshotai/Kimi-K3.1-Pro`) | Synthesized `43` gold-gated tiered DeFi tasks across `17` families (`22` GLM-5.4 + `21` Kimi-K3.1-Pro). | `43` tasks (`~$19.11`). | Diversified training & validation with modern multi-invariant DeFi primitives (ERC-4337, ERC-4626, Permit2, LST queues, perps). |
| **OpenRouter** (`openrouter/google/gemini-4-neon`) | Primary OpenCode orchestration (`O1`) and independent adversarial G2 dataset critique (`O2` → `critic.md`). | `$58.54` metered spend (`316` assistant turns across `O1`/`O2`). | Drove multi-agent architecture, fail-closed gate audits, and synthesis triage. |
| **OpenAI & Mistral** (`gpt-6.1-terra`, `gpt-5.4`, `mistral-large-4-0`, `deepseek-v4-1-flash-1017`) | Synthesized the `184` v1 tasks (`$18.17` metered floor) and all `48` untouched real-world mainnet-incident held-out tasks (`mistral-large-4-0`, `~$17.13` est.), plus delegated Mistral Vibe execution. | `232` tasks + `20` Vibe worker sessions. | Multi-provider task diversity and independent held-out synthesis. |
| **Hugging Face** (`pranay5255/*`) | Public hosting of `6` full bf16 checkpoints (`3` Gemma 4 + `3` Muse-Glimmer-30B), `3` separate datasets (`SolBaxBench`, `solbaxbench-rl-training`, `solbaxbench-trajectories`), and this public static writeup Space. | `6` public models (`~290 GB` total) + `3` public datasets + public Space. | Single-command open reproducibility for judges and the research community. |

---

## 11. Conclusion, Third-Party Materials & All Open-Source Links

Smart contracts expose a sharp blind spot in code generation: **a contract can compile, match the ABI, and pass every functional unit test while still draining user funds.** Once the evaluation foundation is solid, White Circle's 17 policies drive monotonic FullFT GRPO gains on both MoE and Dense architectures without ever seeing hidden exploit suites (`+13.9 pp` on Gemma 4, `+6.9 pp` on Muse-Glimmer-30B), and double Gemma 4's real-world security (`13.2% → 28.5%`, `78.8%` of working contracts secure) when paired with KL-limited Halo SDPO. Meanwhile, our Dense vs. MoE comparison isolates two practical rules: cut dense FullFT GRPO learning rates by ~`4×` relative to sparse MoEs, and mask chain-of-thought tokens (`Answer-Only SDPO`) on reasoning models.

**Third-Party Materials:** Built on `whitecircle/halo` (`competition` branch, `base_commit: 70cd62be9e925056afac9b8fa005bb72573079f8`), `google/gemma-4-26B-A4B-it`, `meta-models/Muse-Glimmer-30B`, Foundry (`forge` / `solc 0.8.24`), and public smart-contract exploit post-mortems. Zero private audit repositories or copied incident source code were used.

### Complete Link Directory
- **X Results Thread:** https://x.com/pranay5255/status/2132093371321872737
- **X Full Article:** https://x.com/pranay5255/status/2132092337920860439
- **X Open-Source Links Reply:** https://x.com/pranay5255/status/2132093375478149574
- **Code (`ft-gemma` submission branch):** https://github.com/pranay5255/halo/tree/ft-gemma
- **Code (`ft-meta` submission branch):** https://github.com/pranay5255/halo/tree/ft-meta
- **Upstream Halo Framework:** https://github.com/whitecircle/halo
- **Dataset — SolBaxBench Eval Suite (61 families, 275 tasks, 18 real-world exploits):** https://huggingface.co/datasets/pranay5255/SolBaxBench
- **Dataset — RL & Distillation Training Data (GRPO + SDPO splits):** https://huggingface.co/datasets/pranay5255/solbaxbench-rl-training
- **Dataset — 5-Harness Coding-Agent Trajectories (TruffleHog `verified_secrets: 0`):** https://huggingface.co/datasets/pranay5255/solbaxbench-trajectories
- **Model — Gemma 4 Primary (KL-Limited WC SDPO, `28.47%` held-out):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored
- **Model — Gemma 4 GRPO R3 Milestone (`27.08%` held-out):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-grpo-r3
- **Model — Gemma 4 Unconstrained SDPO Ablation (`22.92%` held-out):** https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-unanchored
- **Model — Muse-Glimmer-30B Primary (2-Round Low-LR GRPO, `38.19%` held-out):** https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2
- **Model — Muse-Glimmer-30B Post-GRPO SDPO Ablation (`32.64%` held-out):** https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-wc-spark-sdpo
- **Model — Muse-Glimmer-30B Direct SDPO Ablation (`30.56%` held-out, `83.3%` compile):** https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-sdpo-direct
