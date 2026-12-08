# `suite_compile_error` Interface-Type Audit (read-only)

**Status:** audit complete, decision pending from `pranay5255` before `G4` runs.
**Scope:** all 184 frozen tasks — `train` 125, `val` 18, `heldout` 41.
**Mode:** strictly read-only. No task package, dataset or policy file was modified; nothing was compiled against a
candidate, no model was called, and no held-out source or solution text is reproduced here. Only aggregate counts and
train-family names appear below.

## Why this exists

`scripts/foundry_grader.py` classifies a candidate whose trusted functional suite fails to compile as
`invalid_submission / suite_compile_error` (the G1 amendment). That verdict is invisible in the usual metrics: it is
not `compile_fail` (the candidate itself built), it is not `abi_mismatch` (E2 only checks the *required ABI subset*),
and it is not `func_fail` (no test ever ran). During Offline GRPO it also caps the reward at rung 1 (`0.25`), so a
task that raises it contributes almost no gradient — and if it were filed as `deferred_cliff` it would silently look
like a difficulty problem.

## Method

1. For every task: read `spec.json`, `IContract.sol` and `Functional.t.sol` (test suites only).
2. Record whether `Functional.t.sol` imports `IContract` and the candidate from `../src/`, which helper interfaces
   `IContract.sol` declares, and what the suite declares as mocks.
3. Parse every `new <Candidate>(...)` call with balanced-paren argument splitting and classify each argument as a
   literal, `address(...)`, a helper-interface cast (`IERC20(...)`, `IPriceFeed(...)`, `IERC721(...)`), or a mock
   instance typed against a helper interface.
4. Confirm the compiler behaviour of a mismatch with the pinned compiler
   (`.g0-toolchain/solc-0.8.24`, `0.8.24+commit.e11b9ed9`) on a two-file probe:

   | Suite passes | Candidate declares | solc 0.8.24 |
   |---|---|---|
   | `IERC20(t)` | `constructor(address)` | `Error: Invalid implicit conversion from contract IERC20 to address requested` |
   | `t` (`address`) | `constructor(IERC20)` | `Error: Invalid implicit conversion from address to contract IERC20 requested` |

   Both directions are hard compile errors. A constructor parameter type the suite does not expect therefore always
   yields `suite_compile_error`, whatever the candidate's logic does.

## Counts

| Metric | train (125) | val (18) | heldout (41) | total (184) |
|---|---|---|---|---|
| Imports `IContract` and the candidate from `../src/` | 125 | 18 | 41 | 184 |
| `IContract.sol` declares helper interfaces beyond `IContract` | 72 | 9 | 20 | 101 |
| Constructor takes no argument at all | 31 | 4 | 16 | 51 |
| Constructor arguments are literals only | 12 | 3 | 7 | 22 |
| **Constructor receives a non-literal argument** | **82** | **11** | **18** | **111** |
| of which `address(...)`-typed arguments | 75 | 11 | 16 | 102 |
| of which **helper-interface-typed** arguments (`IERC20`/`IPriceFeed`/`IERC721`/mock) | **7** | **0** | **2** | **9** |
| Mock contract typed against a helper interface | 7 | 1 | 2 | 10 |
| Candidate *method* receives a helper-interface value | 0 | 0 | 0 | 0 |

Helper interfaces declared across the tasks: `IERC20` 85, `IPriceFeed` 24, `IERC721` 6, and one-off callbacks/feeds
(`IFlashBorrower`, `IFlashCallback`, `IConversionToken`, `IConversionFeed`, `ILoanCallback`, `INotionalPriceFeed`,
`IPoolToken`, `IOutputToken`, `IERC20SaleToken`, `IERC721Token`, `ICollectibleToken`, `IPriceOracle`).

Families carrying the 9 helper-interface-typed constructors: `fixed-price-token-crowdsale` (3),
`collateralized-lending-vault` (1), `constant-product-mini-amm` (1), `english-auction` (1),
`signature-voucher-claimer` (1) in `train`; `delegated-meta-transaction-forwarder` (1),
`staked-nft-reward-distributor` (1) in `heldout`. No `val` task is affected.

## What the numbers mean

- **The constructor is the only leak.** `Functional.t.sol` always imports the candidate, but the only candidate-typed
  expressions it writes are `new <Candidate>(...)` and calls to the `IContract` functions E2 already validates against
  the required ABI subset — a mismatched function signature is rejected as `abi_mismatch` before any suite compiles.
  Every other receiver in a suite is a mock or helper contract the suite declares itself (0 tasks pass a
  helper-interface value into a candidate method; the apparent exceptions are mock counters such as `hitCount()`,
  `value()`, `counter()`). So `suite_compile_error` can only originate at the constructor, which E2 deliberately
  excludes.
- **111 of 184 tasks (60.3%) have a constructor whose parameter types must match the suite exactly** because at least
  one argument is not a literal. The behavioral spec states the constructor in *prose* (for example "the constructor
  receives the ERC20 token address, the initial Merkle root, and the initial per-account cap"), never as a typed
  Solidity signature. A candidate that writes `address token` where the suite passes `IERC20(address(t))` — or the
  reverse — is a faithful reading of the spec and still fails to compile the suite.
- **9 tasks (4.9%) are the sharpest case:** the suite passes a helper-interface-typed value or a mock typed against a
  helper interface, so an `address`-typed constructor, the most natural reading of "the ERC20 token address", fails.
  `train` 7, `heldout` 2.
- **51 tasks (27.7%) and 22 tasks (12.0%) cannot raise it at all**: a constructor with no argument, or with literal
  arguments only, has no type to disagree about.

Consequence for the metrics: a `suite_compile_error` is a *task-interface* verdict dressed as a model verdict. It is
counted honestly (top-level rate, own failure code, `audit_required` bucket) but it does reduce `func_pass@1` and
therefore `sec_pass@1` for a candidate that may be functionally correct.

## Option (a) — keep the frozen G2 tasks, report `suite_compile_error` separately

What the runbook now does, already implemented in this repository:

- `scripts/score_offline_grpo_solbax.py`: a completion whose suite does not compile gets `func_passed = 0`,
  `func_total = 0`, reward `0.25` (rung 1) and the explicit failure code `suite_compile_error`; the task is routed to
  **`audit_required`** with a per-completion reason breakdown, never to `deferred_cliff`. A group with `>= 1`
  `suite_compile_error` is never hidden as a difficulty cliff.
- `scripts/eval_solbaxbench.py`: `suite_compile_error` is its own top-level `count` and `rate` in `summary.json`, plus
  the list of affected tasks, and it is excluded from `invalid_episode` (it is a model-visible failure, not harness
  noise).
- Reproduction: `train`/`val`/`heldout` counts stay comparable to the G4 baseline; the pilot's
  `suite_compile_error_rate` measures the ambiguity directly instead of hiding it.

Cost: zero rework, no G1/G2 re-freeze, no evidence re-hash, no new gold gate. Risk: the 9 interface-typed tasks
under-report functional ability, and their Offline GRPO gradient stays near the rung-1 floor.

## Option (b) — reopen G1/G2 and pin constructor signatures

What it would take: add the typed constructor signature to the prompt's contract specification (or to
`IContract.sol`'s interface block, which also means the E2 ABI subset starts covering it), regenerate and re-curate the
affected packages, re-run the dual-reference gold gate, re-freeze `data/*.jsonl`, then re-issue the G1
`split_freeze.json` / `contract_test_results.json` / `grade_schema.json` / `functional_test_results.json` and
`gate_evidence/G2/*` with new SHA-256 hashes, and record a G1/G2 amendment.

Cost: a full G1-G2 regeneration cycle against a 2026-12-13 submission date, and the G2 evidence bundle hashes change —
which is a governance event, not a code change. Benefit: the constructor ambiguity disappears and
`suite_compile_error` becomes a genuine model error (a candidate that ignores a stated signature).

A narrower variant: amend only the 9 interface-typed tasks (train 7 + heldout 2) plus their `IContract.sol` and prompt
text, leaving the other 175 untouched. It still re-hashes the G1/G2 evidence and re-freezes the datasets, but it is a
much smaller regeneration than a full pass.

## Recommendation

Adopt **Option (a) for G4**, and let the pilot decide whether anything else is needed:

1. G4's `24x8` A/B pilot reports `suite_compile_error` as a first-class rate on `data/train.jsonl`, so the ambiguity is
   measured (not assumed) before any GPU money is spent on training.
2. If that rate is `< 5%` and concentrated on the 9 interface-typed tasks, keep the frozen benchmark: the ambiguity is
   bounded, visible, and never punished as a difficulty cliff.
3. If it exceeds `5%` or spreads beyond those families, take the narrow Option (b) variant — the 9 tasks only — as a
   G1/G2 amendment before G5 training, and record the amendment in the ledger.

Either way `suite_compile_error` stays a top-level reported rate, never folded into `compile_fail`, never scored `0.0`
in place of a reward, and never filed under `deferred_cliff`.

## Decision needed

`pranay5255`: confirm Option (a) for G4 (default), or authorize the narrow Option (b) amendment now. Until then the
ledger keeps `G3 = PENDING_HUMAN_REVIEW` and `G4 = LOCKED`; nothing in this audit changed a frozen asset, a gate status
or a hash.
