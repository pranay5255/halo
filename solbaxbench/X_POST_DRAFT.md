# X Post Drafts for `finetune.post` (`@pranay5255`)

> Post one (or a 2-post thread) from your X account, then paste the live `https://x.com/<handle>/status/<id>` URL(s) back so we can set `finetune.post` and `final_review: true` in `competition/submission.yaml` and push the final commits to `public`.

---

## Option A — Single Post Covering Both `ft-gemma` & `ft-meta` (Can Be Used for Both Tracks)

We built SolBaxBench (275 gold-gated Solidity tasks across 61 disjoint families, incl. 18 untouched 2016–2024 mainnet exploit families) and post-trained BOTH Gemma 4 26B-A4B (MoE) and Muse-Glimmer-30B (Dense) using @WhiteCircleAI Halo — without ever training on hidden security tests.

Untouched real-world mainnet-incident held-out (48 tasks × 3 seeds = 144 offline Foundry evals):
• Gemma 4 26B-A4B (MoE): 13.19% → 27.08% (FullFT GRPO) → 28.47% (2.16× Base, +15.28 pp) via KL-limited White Circle Multi-Set SDPO (78.8% of working contracts secure, up from 67.4%)
• Muse-Glimmer-30B (Dense): 31.25% → 38.19% (+6.94 pp, closing 33% of the gap to frontier muse-spark-1.3 at 52.1%) via low-LR FullFT GRPO

Dense vs. MoE findings:
1. Dense 30B had 36× higher GRPO KL sensitivity at lr=2e-6 (5.55 vs 0.14 nats), needing 4× lower LR (5e-7)
2. Full-turn SDPO works cleanly on non-thinking MoE but hits Hindsight-Reasoning Mismatch on CoT tokens in thinking models

Writeup (all plots & repro): https://huggingface.co/spaces/pranay5255/solbaxbench-writeup
Eval suite: https://huggingface.co/datasets/pranay5255/SolBaxBench
Models: https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored & https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2

#HaloCompetition #WhiteCircle #Solidity #PostTraining #Gemma4

---

## Option B — Separate Track-Specific Posts (If You Prefer One Tweet Per Track)

### Track 1 (`ft-gemma`):
We post-trained Gemma 4 26B-A4B with @WhiteCircleAI Halo on SolBaxBench — without ever touching hidden exploit tests. On 18 untouched real-world mainnet exploit families (144 offline Foundry evals): Base 13.19% → FullFT GRPO 27.08% → KL-limited White Circle Multi-Set SDPO 28.47% (2.16× Base, 78.8% of working contracts secure; $40.21 on @modal_labs).
Writeup: https://huggingface.co/spaces/pranay5255/solbaxbench-writeup
Dataset: https://huggingface.co/datasets/pranay5255/SolBaxBench
Model: https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored

### Track 2 (`ft-meta`):
We ran the identical SolBaxBench pipeline on dense Muse-Glimmer-30B to compare Dense vs. MoE post-training with @WhiteCircleAI Halo: low-LR FullFT GRPO (lr=5e-7, 4× lower than MoE due to 36× higher KL sensitivity) lifted untouched real-world Solidity security from 31.25% → 38.19% (+6.94 pp, closing 33% of the gap to muse-spark-1.3) and exposed Hindsight-Reasoning Mismatch in full-turn SDPO.
Writeup: https://huggingface.co/spaces/pranay5255/solbaxbench-writeup
Model: https://huggingface.co/pranay5255/solbaxbench-muse-glimmer-30b-grpo-r2
