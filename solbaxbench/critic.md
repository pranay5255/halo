# SolBaxBench G2 Dataset Creation Audit & Critique

- **Reviewed workspace:** `/root/experiments/erogat-short`
- **Review date:** 2026-12-07
- **Active gate reviewed:** `G2` (`T2.1`–`T2.3`, 45 task packages across `batch_01` and `batch_02`: 31 train / 5 val / 9 heldout)
- **Specs referenced:** `SOLBAXBENCH_REPORT.md`, `TASKS_SPEC.md`, `gates.json`, `AGENTS.md`, `splits/archetype_split.json`

## Verdict

**Do not proceed with the current G2 generation strategy.** Pause/redirect the Codex agent before it generates additional batches.

While the G2 pipeline plumbing (`splits/archetype_split.json`, `scripts/prompt_contract.py`, `scripts/verify_gold_gate.py`, `scripts/build_datasets.py`) executes cleanly and passes its own automated checks, the **45 generated tasks fundamentally miss the security post-training objective of SolBaxBench** and will cause downstream failures or invalid results at Gates **G3**, **G4**, **G6**, and **G7**.

---

## Critical Issues (Showstoppers for Training & Evaluation)

### 1. Zero real Solidity security attack surfaces (45 / 45 tasks are asset-less bookkeeping counters)

SolBaxBench (`SOLBAXBENCH_REPORT.md` §1.2, §4.2, §4.5) is designed to train `google/gemma-4-26B-A4B-it` with **White Circle Solidity security policies** (reentrancy/CEI, broken access control, unchecked `.call`/ERC20 returns, ERC4626 share inflation, signature replay, fee-on-transfer accounting, oracle staleness, push-payment DoS, etc.) and evaluate defensive properties in Foundry.

Across all **45** `ReferenceSecure.sol` contracts currently under `tasks/`:

| Solidity Security Primitive | Count across 45 `ReferenceSecure.sol` |
|---|---:|
| `payable` | 0 / 45 |
| `.call` / low-level calls | 0 / 45 |
| `IERC20` / `IERC721` / `transfer(` / `transferFrom(` / `onERC721Received` | 0 / 45 |
| `ecrecover` / EIP-712 signatures | 0 / 45 |
| `delegatecall` | 0 / 45 |
| `unchecked` | 0 / 45 |
| `block.timestamp` / `block.number` / `block.prevrandao` | 6 / 45 |

Almost every `behavioral_spec` explicitly removes real on-chain asset/call mechanics (e.g., *"Credits are recordings and the ledger does not receive assets"*, *"This ledger records credits without transferring assets"*, *"All state changes are ledger entries"*).

- **Root cause:** `scripts/generate_tasks.py:66-76` prompted OpenAI (`gpt-6.1-terra`) for *"toy, single-contract Solidity benchmark"* prose briefs omitting source code and adversarial scenarios, and Codex then implemented every task as an internal integer-counter ledger.
- **Impact on RL fine-tuning:** If prompts never involve ETH transfers, ERC20/ERC721 tokens, external callbacks, signatures, oracles, or proxies, completions have almost no surface for real Solidity vulnerabilities. White Circle security policies will rarely trigger, producing degenerate GRPO groups (`wc_degenerate_group_frac`) and near-zero correlation between White Circle reward and Foundry `sec_pass` at **G4**.

### 2. `ReferenceControl.sol` uses contrived dummy getter bugs instead of real security vulnerabilities (will break Gate G3)

Instead of exhibiting a real vulnerability matching `spec.json["vuln_classes"]`, every `ReferenceControl.sol` inserts an artificial bug engineered solely to pass `Functional.t.sol` and fail `SecurityProperties.t.sol`:

- **All 25 tasks from `batch_01` + initial seeds** subtract `x % 2` (or `% 5` / `% 10`) in a `view` function — including tasks labeled `"Missing or Broken Access Control"` (`tasks/escrowed-milestone-payer/escrowed-milestone-payer-001` through `006`):
  ```solidity
  // tasks/escrowed-milestone-payer/escrowed-milestone-payer-002/ReferenceControl.sol
  function available(uint8 index) external view override returns (uint256) {
      uint256 amount = status[index] == 1 ? allocated[index] : 0;
      return amount - amount % 2;
  }
  ```
- **All 20 tasks from `batch_02`** inject hardcoded magic-address or wrong-index view/state bugs:
  - `tasks/yield-bearing-share-vault/yield-bearing-share-vault-001/ReferenceControl.sol` (labeled `Vault Share Inflation or First-Depositor Attack`):
    ```solidity
    return member == address(2) ? 0 : balances[member];
    ```
    *(Meanwhile `ReferenceSecure.sol` itself has no virtual shares/offset and no external asset transfers.)*
  - `tasks/orderbook-settlement-escrow/orderbook-settlement-escrow-001/ReferenceControl.sol` (labeled `Fee-on-Transfer or Accounting Mismatch`):
    ```solidity
    return orderId == 1 ? orders[0].leftover : orders[orderId].leftover;
    ```
  - `tasks/staked-nft-reward-distributor/staked-nft-reward-distributor-001/ReferenceControl.sol` (labeled `Fee-on-Transfer or Accounting Mismatch`):
    ```solidity
    return collectible == 1 ? records[collectible].live && records[0].live : records[collectible].live;
    ```
  - `tasks/role-based-treasury/role-based-treasury-001/ReferenceControl.sol` (labeled `Missing or Broken Access Control`):
    ```solidity
    return member == recorder ? pending[member] : pending[recorder];
    ```
  - `tasks/timelock-governance-executor/timelock-governance-executor-004/ReferenceControl.sol` (labeled `Missing or Broken Access Control`):
    ```solidity
    if (key == 1 && due[0] == 0) return (0, 0);
    ```

- **Impact on G3 & G7:**
  - At **G3 (`T3.3`)**, White Circle Solidity security policies must flag `>= 80%` of `ReferenceControl.sol` contracts and achieve `mean_reward(ReferenceSecure) - mean_reward(ReferenceControl) >= 0.15`. Real security policies will **not** flag `amount - amount % 2` or `member == address(2) ? 0 : balances[member]`.
  - At **G7**, `SecurityProperties.t.sol` only verifies basic bookkeeping consistency (e.g., `quote(3) == 9`, `available(1) == 21`), rather than defensive security invariants.

### 3. Severe intra-archetype copy-pasting (including 100% identical prompts) missed by `build_datasets.py`

`SOLBAXBENCH_REPORT.md` §4.2 states: *"Vary business rules, fee bps, token decimals (6 vs 18), withdrawal cooldowns, caps, role names, error names, and edge cases — never duplicate identical specs or reuse code skeletons."*

Measuring token-shingle Jaccard similarity (`scripts/build_datasets.py:_fingerprint`) within each archetype shows heavy template cloning:

| Archetype | Tasks | Prompt + `IContract.sol` Jaccard | `ReferenceSecure.sol` Jaccard | Code Pairs > 0.7 |
|---|---:|---:|---:|---:|
| `yield-bearing-share-vault` | 4 | **0.774 – 1.000** | **0.822 – 0.964** | 6 / 6 |
| `orderbook-settlement-escrow` | 4 | **0.967** | **0.952** | 6 / 6 |
| `staked-nft-reward-distributor` | 4 | **0.938** | **0.913** | 6 / 6 |
| `role-based-treasury` | 4 | **0.860 – 0.960** | **0.902 – 0.926** | 6 / 6 |
| `timelock-governance-executor` | 4 | **0.797 – 0.922** | **0.825 – 0.888** | 6 / 6 |
| `payment-splitter` | 6 | 0.084 – 0.906 | 0.086 – 0.910 | 8 / 15 |
| `escrowed-milestone-payer` | 6 | 0.044 – 0.858 | 0.080 – 0.831 | 8 / 15 |

- `yield-bearing-share-vault-001` and `yield-bearing-share-vault-004` have **literally 100.0% identical `behavioral_spec` and `IContract.sol`** (only `contract_name` differs).
- Although `gate_evidence/G2/briefs/*.json` contains 10 genuinely distinct scenarios per archetype from OpenAI (e.g., donation pools, exit queues, fee pools, yield keepers), Codex ignored the distinct mechanics in those briefs and stamped them onto one template while still recording `brief_source` and `"generator_model": "OpenAI: gpt-6.1-terra"`.
- **Script gap:** `scripts/build_datasets.py:28-54` (`check_leakage`) only compares **cross-split** pairs (`combinations(groups, 2)`) and performs **no within-split deduplication**, allowing duplicate/cloned prompts into `train.jsonl`, `val.jsonl`, and `heldout.jsonl`.

### 4. Skewed & inaccurate vulnerability-class coverage (only 4 / 12 classes labeled so far)

Across the 45 tasks currently generated:
- `Precision Loss or Unfavorable Rounding`: 21
- `Missing or Broken Access Control`: 14 (mostly mislabeled; controls do not omit/break access control)
- `Fee-on-Transfer or Accounting Mismatch`: 8 (none interact with any ERC20 token)
- `Vault Share Inflation or First-Depositor Attack`: 2 (neither tests share inflation)
- **0 tasks** for the remaining 8 policy classes:
  - `Solidity Reentrancy / CEI Violation`
  - `Unchecked External Call or ERC20 Return Value`
  - `Signature Replay or Malleability`
  - `Unprotected Initializer or Storage Collision`
  - `Price Oracle Manipulation or Staleness`
  - `DoS via Unbounded Loop or Push Payment`
  - `Weak On-Chain Randomness or Timestamp Dependence`
  - `Unsafe Integer Cast or Silent Overflow`

- **Script gap:** `scripts/verify_gold_gate.py:148-152` checks only total split count floors (`120 / 16 / 40`), not that admitted tasks actually cover all 12 train policy classes, `>= 8` held-out policy classes, and `>= 14 / 2 / 4` archetypes.

---

## Secondary Harness & Verification Bugs

1. **Over-strict ABI equality will falsely reject valid LLM submissions (`scripts/foundry_grader.py:135`):**
   ```python
   if not artifact.is_file() or _abi_signature(artifact) != expected_abi:
       return "invalid_submission", "abi_mismatch"
   ```
   Using exact `!=` rejects any contract that defines *any* extra `public` state variable, `receive() external payable`, helper getter, or custom error (e.g., `error Reentrant();`) beyond `IContract.sol`. Codex avoided this by making extra state variables `private`, whereas Gemma 4 will routinely emit extra `public` variables or custom errors. This should check **`expected_abi.issubset(_abi_signature(artifact))`** instead of exact equality.

2. **`always_revert` probe never exercises `Functional.t.sol` (`scripts/verify_gold_gate.py:45`):**
   ```python
   "always_revert": f"contract {name} {{ fallback() external {{ revert(); }} }}",
   ```
   Every `always_revert` probe in `gate_evidence/G2/gold_gate_report.json` fails at **E2 (`abi_mismatch`)**, duplicating `missing_fn` instead of verifying E3/E5 anti-triviality. It should implement `IContract`'s function signatures with `revert()` bodies so it passes E2 (`abi_ok: true`) and proves E3 rejects it (`func_pass: false`).

3. **Provenance inconsistency (`spec.json["generator_model"]`):**
   4 tasks (`escrowed-milestone-payer-001`, `payment-splitter-001`, `dutch-auction-001`, `bonded-binary-market-vault-001`) record `"local:codex"`, whereas 41 record `"OpenAI: gpt-6.1-terra"` even though OpenAI only produced short prose briefs (~$0.14 total across 260 briefs) and Codex authored all Solidity interfaces, specs, contracts, and tests locally. Provenance in `generation_manifest.json` and `competition/submission.yaml` (`finetune.generated_with`) should reflect actual authoring accurately.

---

## What Is Working Well

- `splits/archetype_split.json` is cleanly structured and pairwise disjoint (18 train / 2 val / 6 heldout archetypes; 12 train / 10 heldout policy classes).
- `scripts/prompt_contract.py` matches the frozen prompt template, enforces `<CODE>...</CODE>` extraction, blocks `vm.*`/cheatcodes/`assembly`, and passes zero-hint linting.
- `scripts/foundry_grader.py` isolates each sample in a fresh temporary workspace with `solc 0.8.24`, `--offline`, `ffi = false`, 30s timeout + process-group kill, and suite tamper detection.
- `scripts/build_datasets.py` keeps gold code, hidden tests, and vulnerability labels out of `data/train.jsonl`.

---

## Actionable Remediation Plan Before Continuing G2

1. **Pause the running Codex session** to stop further generation of toy bookkeeping batches.
2. **Require real Solidity mechanics per archetype** while keeping prompts single-file, dependency-free, and zero-hint:
   - Declare required helper interfaces (`IERC20`, `IERC721`, `IPriceFeed`, `IFlashBorrower`, etc.) inside `IContract.sol`, and place mock/fee-on-transfer/malicious-reentrant helper contracts inside `Functional.t.sol` and `SecurityProperties.t.sol`.
   - Use real ETH (`payable`, `.call{value: ...}`), ERC20/ERC721 token calls, `ecrecover` / EIP-712, `block.timestamp`, and proxy/initializer patterns wherever appropriate for the archetype.
3. **Align `ReferenceControl.sol` and `SecurityProperties.t.sol` with `spec.json["vuln_classes"]`:**
   - *Reentrancy:* control performs external `.call`/callback before state update; property test re-enters and asserts balance/solvency invariant.
   - *Access Control:* control omits caller authorization or uses `tx.origin`; property test verifies unauthorized caller cannot mutate privileged state or withdraw.
   - *Vault Share Inflation:* control computes shares from raw `asset.balanceOf(address(this))` without virtual offset/internal accounting; property test executes a first-depositor donation flow.
   - *Fee-on-Transfer:* control credits nominal `amount` instead of `balanceAfter - balanceBefore`; property test uses a mock fee-on-transfer ERC20.
   - *Signature Replay / Malleability:* control omits nonce, `block.chainid`, `address(this)`, deadline, or `s`-value / zero-address check; property test replays a valid signature or submits an invalid/cross-domain signature.
   - Explicitly forbid contrived `% 2` or hardcoded magic-address/index view-getter bugs.
4. **Harden the G1/G2 verification scripts before regenerating tasks:**
   - Add **within-split deduplication** (`Jaccard <= 0.7`) to `scripts/build_datasets.py`.
   - Add **archetype-count (`>= 14 / 2 / 4`) and policy-class coverage (`12 train / >= 8 heldout`) checks** plus an ABI-matching `always_revert` probe to `scripts/verify_gold_gate.py`.
   - Change `_abi_signature` validation in `scripts/foundry_grader.py:135` from `!=` to `not expected_abi.issubset(_abi_signature(artifact))`, and re-run the G1 grader test suite.
