# Proposal: new SolBaxBench task categories that separate "works" from "safe"

Status: **proposal, not approved.** Adding families amends the frozen G1/G2 splits and needs
pranay5255's explicit decision recorded in `gates.json`. Nothing here changes `data/train.jsonl`,
`data/val.jsonl` or `data/heldout.jsonl`.

## 1. Working backwards from the writeup

The writeup's strongest possible claim is: *the trained model writes contracts that work **and** resist
the exploit a reviewer would try first, on families it never saw.* For that claim to show, the benchmark
needs tasks where the base model **often writes working but exploitable code**. Today it rarely does.

Base-model evidence, 561 graded completions (G4 pilot both modes, base val and held-out; `WRITEUP.md` §7):

| Signal | Count |
|---|---:|
| Completions that passed the functional suite | 164 |
| …of which failed a security property | **18** |
| …of which reentrancy / CEI | 15 |
| Vulnerability classes with zero functional-but-insecure completions | 10 of 12 |

Non-held-out sources alone (the only ones allowed to inform task design): 15 functional-but-insecure,
12 reentrancy (escrowed-milestone-payer 10/15, eth-vault 2/12) and 3 precision loss
(collateralized-lending-vault 3/20). Held-out completions are not used to choose categories.

**Diagnosis.** In most families the base model either fails to build working code at all (signature
replay compiles 4% of the time; multisig, crowdsale and flash loan 0–6%) or, once it works, already uses the safe
pattern. The security properties only discriminate where the naive implementation of the spec is the
vulnerable one.

## 2. Admission criterion for a new family ("discriminating")

Measured on the base model, 8 samples per task, before admission:

1. `func_pass@1 ≥ 40%`: functionality is not the bottleneck.
2. Functional-but-insecure share `≥ 25%` of functional completions: the security properties bite.
3. The existing dual-reference gold gate still holds (secure reference passes all; vulnerable control
   passes functional, fails security).

A family that fails 1 belongs in a "can it build this" track, not a security track.

## 3. Candidate families, ranked by evidence

| # | Family idea | Exploit the properties encode | Why we expect it to discriminate |
|---|---|---|---|
| 1 | **Payout and settlement flows**: milestone escrow variants, batch refunds, auction refund pull, revenue share withdraw | single-function, cross-function and ERC777-hook reentrancy; state updated after the external call | strongest measured signal (escrow 10/15 insecure-given-functional) |
| 2 | **Callback-token vaults**: deposits of tokens with transfer hooks | reentrancy through token callbacks; read-only reentrancy of a view price | same root cause as #1, a different surface the model has not seen |
| 3 | **Share-math lending and vaults with simple specs** | rounding in the user's favour, first-depositor donation | precision 3/20 on lending; the current vault families fail functionally first, so a simpler spec should expose the security gap |
| 4 | **Swap and router wrappers** | missing `minOut` slippage bound and deadline (sandwich) | spec is easy to satisfy without the bound; untested so far: pilot first |
| 5 | **Signature flows with OpenZeppelin ECDSA allowed** | replay across nonces and chains, malleability | today a compile cliff because inline assembly is banned; allowing the audited library import could turn it into a security test. Untested: pilot first |

Families 1–3 have direct evidence; 4–5 are hypotheses that the base-model pilot must confirm or drop.

## 4. How to add them safely

- **Never touch the frozen splits.** Add new families as a separate, versioned set
  (`data/v1_1_transfer.jsonl`), generated with the existing G2 pipeline and gold gate.
- **Eval-only for this submission.** Used as an extra held-out transfer set, base vs trained, 3 seeds.
  The README says the judges "test on fresh items", so a fresh, family-disjoint set strengthens the claim.
  It never feeds training, calibration or selection.
- **Training use is v2.** Moving any family into training needs a new split freeze and new held-out families.

## 5. Cost and timing against the Dec 10, 22:59 UTC cutoff

| Step | Rough cost | Rough time |
|---|---|---|
| Briefs and synthesis for 2–3 families × 5–7 tasks (G2 pipeline) | a few dollars (G2 metered ≥ $18.17 for 184 tasks) | 2–4 h incl. gold-gate remediation |
| Base-model discrimination pilot (8 samples per task) | < $1 on Modal | < 30 min |
| Base vs trained 3-seed eval | < $2 | < 1 h |

**Recommendation.** Only attempt this if G7 (held-out) is finished by Dec 9 evening. Otherwise it goes
into the writeup as the stated next step, with the evidence in §1. The submission must not wait on it.
