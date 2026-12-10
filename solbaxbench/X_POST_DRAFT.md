# X Post Draft for `finetune.post` (`@pranay5255`)

## Main Post (Single Punchy Post — replace `<WRITEUP_URL>` before posting)

We post-trained Gemma 4 26B-A4B with @WhiteCircleAI Halo to write exploit-resistant Solidity smart contracts — without ever training on hidden security tests.

On 18 untouched real-world mainnet-incident contract families (48 tasks × 3 seeds = 144 offline Foundry evals):
• Base Gemma 4 26B-A4B: 13.19% sec_pass@1 (67.4% sec|func — 1 in 3 working contracts are still exploitable!)
• 3-Round FullFT Offline GRPO (Foundry functional + White Circle 17-policy reward): 27.08% (+13.89 pp, 2.05×)
• Stock Vanilla Halo SDPG: 21.53% (-5.55 pp regression)
• Unanchored Patched SDPO (ref_kl=0): 22.92% (OOD drift!)
• Anchored Patched SDPO + White Circle Multi-Set Varying-Policy Feedback (ref_kl=0.05, $0 extra rollouts): 28.47% (+15.28 pp, 2.16× Base, +11.35 pp sec|func, 10/18 mainnet families improved!)

Key lesson: Rich per-policy White Circle feedback + pure distillation (`sft_loss_weight=0`) + a frozen reference-KL anchor (`0.05`) turns GRPO's own failed rollouts into a massive OOD security boost.

Total clean-cycle GPU spend on @modal_labs H200s: $39.97.

Writeup: <WRITEUP_URL>
Primary model (Anchored WC-SDPO): https://huggingface.co/pranay5255/solbaxbench-gemma4-26b-a4b-wc-sdpo-anchored
GRPO R3 + Unanchored Ablation + 275-task dataset: https://huggingface.co/datasets/pranay5255/solbaxbench-final

#HaloCompetition #ftgemma #WhiteCircle #Solidity #AI
