# SolBaxBench real-world extension (eval-only)

Families anchored to publicly documented exploit patterns (The DAO, Lendf.Me, Rari Fuse, Hundred,
Opyn, bZx, Beanstalk, Nomad, Parity, Qubit, …), re-created as minimal, original, single-contract tasks
in the frozen SolBaxBench format. Goal: tasks where **the natural implementation of the spec is the
exploitable one**, so `sec_pass@1` separates "works" from "safe" (see `docs/TASK_CATEGORY_PROPOSAL.md`).

## Rules
- **Eval-only.** Never used for training, calibration or checkpoint selection without a G1/G2 amendment
  recorded in `gates.json` by pranay5255.
- **Frozen artifacts untouched.** `splits/`, `tasks/`, `data/` and `gate_evidence/` are not modified.
- **De-duplicated** (Jaccard ≤ 0.65) against all 184 frozen tasks, held-out included, and within the extension.
- **Same gold gate as G2.** The secure reference passes functional and security tests; the vulnerable
  control passes functional tests and fails security.
- **No incident code is copied.** Each incident in `candidates.json` needs a public `source_url` before publication.

## Files
| Path | What |
|---|---|
| `candidates.json` | 18 families: vulnerability class, natural trap, exploit to model, incidents, evidence, priority |
| `tasks/<family>/<task_id>/` | Admitted packages (same 7 files as `tasks/`) |
| `manifest.json` | task → family, incidents, generator, package hash |
| `synthesis_log.jsonl`, `synthesis_summary.json` | Every attempt, repairs, token usage |
| `realworld.jsonl` | Eval dataset produced by `scripts/export_realworld.py` |

## Pipeline
```bash
# 1. Synthesize (Mistral; OpenAI refuses the anchored prompt as possible cyber risk)
python scripts/synthesize_realworld.py --backends "Mistral:mistral-large-4-0:low" --workers 6
# 2. Export the eval dataset
python scripts/export_realworld.py
# 3. Discrimination pilot on the BASE model (8 samples per task), then admit families that meet:
#    base func_pass@1 >= 0.40 and insecure-given-functional >= 0.25 (candidates.json: admission_criterion)
python scripts/eval_solbaxbench.py --dataset extensions/realworld/realworld.jsonl \
    --tasks-root extensions/realworld/tasks --output-dir eval_results/realworld/base_pilot ...
# 4. G7-style comparison: base vs selected checkpoint, 3 seeds, on the admitted families only
```

## Status
- 2026-12-08 21:32: Mistral `deepseek-v4-1-flash` smoke failed (every call hit the 12k output cap).
- 2026-12-08 21:43: `rw-milestone-escrow-payout-r01` admitted (Mistral `mistral-large-4-0`, 3 repairs).
  OpenAI `gpt-6.1-terra` returned HTTP 400 "flagged for possible cybersecurity risk" on the anchored prompt.
- 2026-12-08 22:29: full run finished: 48 tasks admitted across all 18 families; 48/48 re-pass the gold gate
  (`gold_gate_recheck.json`); `realworld.jsonl` exported (48 rows).

| Family | Admitted / target | Class |
|---|---:|---|
| rw-milestone-escrow-payout | 4/5 | Reentrancy |
| rw-hook-token-lending-pool | 5/5 | Reentrancy |
| rw-cross-function-borrow-market | 4/5 | Reentrancy |
| rw-readonly-pool-price | 3/4 | Reentrancy |
| rw-empty-market-share-vault | 5/5 | Vault share inflation |
| rw-share-rounding-lender | 1/4 | Precision loss |
| rw-batch-payable-router | 2/4 | Accounting mismatch |
| rw-spot-price-collateral | 4/4 | Oracle manipulation |
| rw-snapshot-governance | 2/4 | Access control |
| rw-message-inbox-root | 2/4 | Unprotected initializer |
| rw-wallet-initializer | 3/3 | Unprotected initializer |
| rw-permit-deposit-router | 1/4 | Unchecked call |
| rw-deposit-handler-no-code | 3/3 | Unchecked call |
| rw-deflationary-token-pool | 1/3 | Fee-on-transfer |
| rw-throne-push-refund | 2/3 | DoS push payment |
| rw-reveal-mint-randomness | 2/3 | Weak randomness |
| rw-chain-bound-voucher | 2/3 | Signature replay |
| rw-batch-transfer-overflow | 2/3 | Unsafe cast / overflow |
