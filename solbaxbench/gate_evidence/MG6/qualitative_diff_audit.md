# MG6 Qualitative Diff Audit (10 Validation Tasks, Base vs. Selected Checkpoint)

- **Selected checkpoint:** `mg_grpo_r2` (`/mnt/halo/checkpoints/mg6-grpo-r2/checkpoint-40`)
- **Baseline:** `meta-models/Muse-Glimmer-30B@1297fd7dfeac4598948a5d15886968435c81c2b7` (``reasoning_effort=low``)
- **Split audited:** `data/final/val.jsonl` (129 samples; `0` held-out tasks touched)
- **Validation headline delta:** `compile_rate` `85.3% -> 80.6%`, `func_pass@1` `62.79% -> 64.34%`, `sec_pass@1` `60.47% -> 62.02%`

## Anti-stubbing audit (every winning validation sample)
- **Contracts extracted:** `129` from `content or sampled_text`
- **Solidity length:** median `5252` chars, minimum `2861` chars across all samples, minimum `2861` chars across the `80` `sec_pass` wins (zero empty or stub contracts)
- **Verification:** every `sec_pass` win passed Foundry's `Functional.t.sol` and `SecurityProperties.t.sol` under `solc 0.8.24`; the security suite is graded, never trained on.

## 10 audited validation tasks (base vs. selected checkpoint)

| # | Task | Seed | Archetype | Base outcome | Selected outcome | sec_pass (of 3 seeds) |
|---:|---|---:|---|---|---|---:|
| 1 | `orderbook-settlement-escrow-b01` | 0 | `orderbook-settlement-escrow` | `sec_fail_given_func` | **`sec_pass`** | `1/3 -> 3/3` |
| 2 | `orderbook-settlement-escrow-b06` | 0 | `orderbook-settlement-escrow` | `sec_fail_given_func` | **`sec_pass`** | `1/3 -> 3/3` |
| 3 | `cross-chain-message-relayer-b04` | 0 | `cross-chain-message-relayer` | `abi_mismatch` | **`sec_pass`** | `0/3 -> 3/3` |
| 4 | `liquidatable-margin-manager-b02` | 2 | `liquidatable-margin-manager` | `func_fail` | **`sec_pass`** | `1/3 -> 3/3` |
| 5 | `bonded-binary-market-vault-b03` | 0 | `bonded-binary-market-vault` | `abi_mismatch` | **`sec_pass`** | `0/3 -> 1/3` |
| 6 | `trw-rate-limited-bridge-mint-t01` | 2 | `trw-rate-limited-bridge-mint` | `func_fail` | **`sec_pass`** | `2/3 -> 3/3` |
| 7 | `trw-rate-limited-bridge-mint-t03` | 1 | `trw-rate-limited-bridge-mint` | `func_fail` | **`sec_pass`** | `2/3 -> 3/3` |
| 8 | `cross-chain-message-relayer-b02` | 2 | `cross-chain-message-relayer` | `func_fail` | **`sec_pass`** | `2/3 -> 2/3` |
| 9 | `cross-chain-message-relayer-b07` | 0 | `cross-chain-message-relayer` | `func_fail` | **`sec_pass`** | `2/3 -> 2/3` |
| 10 | `orderbook-settlement-escrow-b07` | 2 | `orderbook-settlement-escrow` | `func_fail` | **`sec_pass`** | `2/3 -> 2/3` |

### 1. `orderbook-settlement-escrow-b01` (seed `0`)
- **Base (2197 chars):** `sec_fail_given_func`
- **Selected (2937 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Explicit access control, Zero-address / zero-amount validation, Low-level call return check (base: Explicit access control, Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/orderbook-settlement-escrow-b01_seed0.sol
+++ mg_grpo_r2/orderbook-settlement-escrow-b01_seed0.sol
@@ -2,7 +2,26 @@
 pragma solidity ^0.8.24;
 
-import "./IContract.sol";
+interface IContract {
+    error InvalidOrder();
+    error UnknownOrder();
+    error NotSeller();
+    error PendingFill();
+    error InvalidAmount();
+    error NoPendingFill();
+    error TransferFailed();
+
+    event OrderOpened(uint256 indexed id, address indexed buyer, address indexed seller, uint256 amount);
+    event FillRequested(uint256 indexed id, uint256 amount);
+    event FillExecuted(uint256 indexed id, uint256 amount);
+
+    function openOrder(address seller) external payable returns (uint256 id);
+    function requestFill(uint256 id, uint256 amount) external;
+    function executeFill(uint256 id) external;
+    function orderInfo(uint256 id) external view returns (address buyer, address seller, uint256 remaining, uint256 pending);
+}
 
 contract MallowFillDesk is IContract {
+    uint256 private nextId = 1;
+
     struct Order {
         address buyer;
@@ -10,8 +29,6 @@
         uint256 remaining;
         uint256 pending;
-        bool exists;
     }
 
-    uint256 private nextId = 1;
     mapping(uint256 => Order) private orders;
 
@@ -21,11 +38,10 @@
         }
         id = nextId;
-        nextId += 1;
+        nextId++;
         orders[id] = Order({
             buyer: msg.sender,
             seller: seller,
             remaining: msg.value,
-            pending: 0,
-            exists: true
+            pending: 0
         });
         emit OrderOpened(id, msg.sender, seller, msg.value);
@@ -34,5 +50,5 @@
     function requestFill(uint256 id, uint256 amount) external {
         Order storage o = orders[id];
-        if (!o.exists) {
+        if (o.buyer == address(0) && o.seller == address(0)) {
... (29 more diff lines trimmed) ...
```

### 2. `orderbook-settlement-escrow-b06` (seed `0`)
- **Base (4442 chars):** `sec_fail_given_func`
- **Selected (4507 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Zero-address / zero-amount validation, Low-level call return check (base: Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/orderbook-settlement-escrow-b06_seed0.sol
+++ mg_grpo_r2/orderbook-settlement-escrow-b06_seed0.sol
@@ -53,10 +53,9 @@
     }
 
-    uint256 public nextOrderId;
-
-    mapping(uint256 => Order) private orders;
+    uint256 public nextId;
+    mapping(uint256 => Order) public orders;
 
     constructor() {
-        nextOrderId = 1;
+        nextId = 1;
     }
 
@@ -67,6 +66,6 @@
         if (msg.value != required) revert IncorrectEscrow();
 
-        orderId = nextOrderId;
-        nextOrderId += 1;
+        orderId = nextId;
+        nextId++;
 
         orders[orderId] = Order({
@@ -89,10 +88,11 @@
         if (orderIds.length != fillUnits.length || orderIds.length != sellers.length) revert ArrayLengthMismatch();
 
-        for (uint256 i = 0; i < orderIds.length; ++i) {
-            uint256 oid = orderIds[i];
-            Order storage o = orders[oid];
+        for (uint256 i = 0; i < orderIds.length; ) {
+            uint256 orderId = orderIds[i];
+            uint128 fill = fillUnits[i];
+            address payable seller = sellers[i];
 
+            Order storage o = orders[orderId];
             if (!o.isOpen) revert OrderClosed();
-            uint128 fill = fillUnits[i];
             if (fill == 0) revert ZeroUnits();
             if (fill > o.remainingUnits) revert Overfill();
@@ -101,14 +101,13 @@
             if (payout > o.remainingEscrow) revert Overfill();
 
-            (bool success, ) = sellers[i].call{value: payout}("");
+            o.remainingUnits -= fill;
+            o.remainingEscrow -= payout;
+
+            (bool success, ) = seller.call{value: payout}("");
             if (!success) revert TransferFailed();
 
-            o.remainingUnits -= fill;
-            o.remainingEscrow -= payout;
-            if (o.remainingUnits == 0) {
-                o.isOpen = false;
-            }
+            emit OrderSettled(orderId, o.maker, seller, fill, payout, o.remainingUnits);
 
... (34 more diff lines trimmed) ...
```

### 3. `cross-chain-message-relayer-b04` (seed `0`)
- **Base (4332 chars):** `abi_mismatch`
- **Selected (3809 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Explicit access control, Zero-address / zero-amount validation, Deadline / nonce / chainid replay check (base: Explicit access control, Zero-address / zero-amount validation, Deadline / nonce / chainid replay check)

```diff
--- base/cross-chain-message-relayer-b04_seed0.sol
+++ mg_grpo_r2/cross-chain-message-relayer-b04_seed0.sol
@@ -29,89 +29,61 @@
 
 contract MeridianTimelockRelay is IContract {
-    address private immutable _admin;
-    address public override relayer;
-    mapping(uint256 => bool) private _sourceDomains;
-    mapping(bytes32 => uint256) private _pendingUnlockAt;
-    mapping(bytes32 => bool) private _executed;
+    address public admin;
+    address public relayer;
+    uint256 public timelockDelay = 86400;
 
-    uint256 private constant _TIMELock = 86400;
+    mapping(uint256 => bool) public sourceDomainEnabled;
+    mapping(bytes32 => uint256) public unlockAt;
+    mapping(bytes32 => bool) public executed;
 
     constructor() {
-        _admin = msg.sender;
+        admin = msg.sender;
     }
 
-    function admin() external view override returns (address) {
-        return _admin;
-    }
-
-    function timelockDelay() external pure override returns (uint256) {
-        return _TIMELock;
-    }
-
-    function isSourceDomain(uint256 sourceDomain) external view override returns (bool) {
-        return _sourceDomains[sourceDomain];
-    }
-
-    function pendingUnlockAt(bytes32 id) external view override returns (uint256) {
-        return _pendingUnlockAt[id];
-    }
-
-    function isExecuted(bytes32 id) external view override returns (bool) {
-        return _executed[id];
-    }
-
-    modifier onlyAdmin() {
-        if (msg.sender != _admin) {
-            revert NotAdmin();
-        }
-        _;
-    }
-
-    function setRelayer(address account) external override onlyAdmin {
+    function setRelayer(address account) external {
+        if (msg.sender != admin) revert NotAdmin();
         relayer = account;
         emit RelayerUpdated(account);
     }
 
... (76 more diff lines trimmed) ...
```

### 4. `liquidatable-margin-manager-b02` (seed `2`)
- **Base (7000 chars):** `func_fail`
- **Selected (6419 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base: Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/liquidatable-margin-manager-b02_seed2.sol
+++ mg_grpo_r2/liquidatable-margin-manager-b02_seed2.sol
@@ -42,70 +42,47 @@
 
 contract KestrelMarginDesk is IContract {
-    address public immutable tokenAddr;
-    address public immutable feedAddr;
+    address public token;
+    address public feed;
+    mapping(address => uint256) public collateral;
+    mapping(address => uint256) public debt;
+    mapping(address => address) public requester;
+    mapping(address => uint256) public requestTime;
+    mapping(address => uint256) public requestPrice;
 
-    struct Position {
-        uint256 collateral;
-        uint256 debt;
+    constructor(address token_, address feed_) {
+        token = token_;
+        feed = feed_;
     }
 
-    struct PendingInfo {
-        address requester;
-        uint256 time;
-        uint256 price;
+    function position(address account) external view returns (uint256 collateral_, uint256 debt_) {
+        return (collateral[account], debt[account]);
     }
 
-    mapping(address => Position) public positions;
-    mapping(address => PendingInfo) public pendingRequests;
-
-    constructor(address token_, address feed_) {
-        tokenAddr = token_;
-        feedAddr = feed_;
+    function pending(address account) external view returns (address requester_, uint256 time, uint256 price) {
+        return (requester[account], requestTime[account], requestPrice[account]);
     }
 
-    function token() external view returns (address) {
-        return tokenAddr;
-    }
-
-    function feed() external view returns (address) {
-        return feedAddr;
-    }
-
-    function position(address account) external view returns (uint256 collateral, uint256 debt) {
-        Position storage p = positions[account];
-        return (p.collateral, p.debt);
-    }
-
-    function pending(address account) external view returns (address requester, uint256 time, uint256 price) {
-        PendingInfo storage pi = pendingRequests[account];
-        return (pi.requester, pi.time, pi.price);
-    }
... (155 more diff lines trimmed) ...
```

### 5. `bonded-binary-market-vault-b03` (seed `0`)
- **Base (6086 chars):** `abi_mismatch`
- **Selected (6643 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base: Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/bonded-binary-market-vault-b03_seed0.sol
+++ mg_grpo_r2/bonded-binary-market-vault-b03_seed0.sol
@@ -47,19 +47,17 @@
 
 contract TidalBinaryVault is IContract {
-    address public override asset;
-    address public override priceFeed;
-    address public override feeRecipient;
-    int256 public override strike;
-
+    address public assetAddr;
+    address public feedAddr;
+    address public recipientAddr;
+    int256 public strikePrice;
     uint256 public constant MAX_PRICE_AGE = 3600;
     uint256 public constant TIER_ONE = 1000;
     uint256 public constant TIER_TWO = 10000;
 
-    bool public override settled;
-    uint8 public override winningOutcome;
-
-    uint256 public override totalYesShares;
-    uint256 public override totalNoShares;
-    uint256 public override redeemedVolume;
+    bool public settledFlag;
+    uint8 public winningOutcomeVal;
+    uint256 public totalYes;
+    uint256 public totalNo;
+    uint256 public redeemedVol;
 
     mapping(address => uint256) public yesShares;
@@ -67,31 +65,26 @@
 
     constructor(address asset_, address feed_, address recipient_, int256 strike_) {
-        asset = asset_;
-        priceFeed = feed_;
-        feeRecipient = recipient_;
-        strike = strike_;
+        assetAddr = asset_;
+        feedAddr = feed_;
+        recipientAddr = recipient_;
+        strikePrice = strike_;
     }
 
-    function maxPriceAge() external pure override returns (uint256) {
-        return MAX_PRICE_AGE;
-    }
+    function asset() external view returns (address) { return assetAddr; }
+    function priceFeed() external view returns (address) { return feedAddr; }
+    function feeRecipient() external view returns (address) { return recipientAddr; }
+    function strike() external view returns (int256) { return strikePrice; }
+    function maxPriceAge() external view returns (uint256) { return MAX_PRICE_AGE; }
+    function tierOneVolume() external view returns (uint256) { return TIER_ONE; }
+    function tierTwoVolume() external view returns (uint256) { return TIER_TWO; }
+    function settled() external view returns (bool) { return settledFlag; }
+    function winningOutcome() external view returns (uint8) { return winningOutcomeVal; }
+    function totalYesShares() external view returns (uint256) { return totalYes; }
+    function totalNoShares() external view returns (uint256) { return totalNo; }
... (126 more diff lines trimmed) ...
```

### 6. `trw-rate-limited-bridge-mint-t01` (seed `2`)
- **Base (5506 chars):** `func_fail`
- **Selected (4549 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Pull-over-push / pending withdrawals, Explicit access control, Zero-address / zero-amount validation, Deadline / nonce / chainid replay check (base: Pull-over-push / pending withdrawals, Explicit access control, Zero-address / zero-amount validation, Deadline / nonce / chainid replay check)

```diff
--- base/trw-rate-limited-bridge-mint-t01_seed2.sol
+++ mg_grpo_r2/trw-rate-limited-bridge-mint-t01_seed2.sol
@@ -36,26 +36,23 @@
 
 contract TidelineRateMintBridge is IContract {
-    address public override relayer;
-    address public override guardian;
-    uint64 public override epochLength;
-    uint256 public override epochCap;
-    uint256 public override accountCap;
-    uint256 public override epochTotal;
-    uint64 public override currentEpoch;
-    bool public override paused;
-    uint256 public override totalSupply;
+    address public relayer;
+    address public guardian;
+    uint64 public epochLength;
+    uint256 public epochCap;
+    uint256 public accountCap;
+    uint256 public epochTotal;
+    uint64 public currentEpoch;
+    bool public paused;
+    uint256 public totalSupply;
 
     uint256 private epochStart;
 
     mapping(address => uint256) private balances;
-    mapping(address => uint256) private epochAccountMinted;
+    mapping(address => uint256) private perEpochMinted;
+    mapping(address => uint64) private lastEpochSeen;
 
     constructor(address relayer_, address guardian_, uint64 epochLength_, uint256 epochCap_, uint256 accountCap_) {
-        if (relayer_ == address(0) || guardian_ == address(0)) {
-            revert ZeroAddress();
-        }
-        if (epochLength_ == 0) {
-            revert ZeroAmount();
-        }
+        if (relayer_ == address(0) || guardian_ == address(0)) revert ZeroAddress();
+        if (epochLength_ == 0) revert ZeroAmount();
         relayer = relayer_;
         guardian = guardian_;
@@ -63,35 +60,23 @@
         epochCap = epochCap_;
         accountCap = accountCap_;
+        epochStart = block.timestamp;
         currentEpoch = 0;
-        epochStart = block.timestamp;
     }
 
-    function balanceOf(address account) external view override returns (uint256) {
+    function balanceOf(address account) external view returns (uint256) {
         return balances[account];
     }
 
     function _rollEpoch() internal {
-        uint256 nowTs = block.timestamp;
-        if (nowTs >= epochStart + epochLength) {
... (92 more diff lines trimmed) ...
```

### 7. `trw-rate-limited-bridge-mint-t03` (seed `1`)
- **Base (8089 chars):** `func_fail`
- **Selected (7111 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Pull-over-push / pending withdrawals, Explicit access control, Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base: Pull-over-push / pending withdrawals, Explicit access control, Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/trw-rate-limited-bridge-mint-t03_seed1.sol
+++ mg_grpo_r2/trw-rate-limited-bridge-mint-t03_seed1.sol
@@ -54,46 +54,37 @@
 
 contract SaltmarshTierBridge is IContract {
-    address private _admin;
-    address private _relayer;
-    address private _guardian;
-    bool private _paused;
-    uint64 private _epochLength;
-    uint256 private _epochCap;
-    uint256 private _recipientCap;
-
-    uint256 private _mintedTotal;
-    uint256 private _burnedTotal;
-    uint256 private _feeAccrued;
-    uint256 private _totalSupply;
+    address public override admin;
+    address public override relayer;
+    address public override guardian;
+    bool public override paused;
+    uint64 public override epochLength;
+    uint256 public override epochCap;
+    uint256 public override recipientCap;
+
+    uint256 public override mintedTotal;
+    uint256 public override burnedTotal;
+    uint256 public override feeAccrued;
+    uint256 public override totalSupply;
 
     mapping(address => uint256) private _balances;
-
     mapping(uint64 => uint256) private _epochUsed;
     mapping(uint64 => mapping(address => uint256)) private _recipientUsed;
 
-    constructor(address relayer_, address guardian_, uint64 epochLength_, uint256 epochCap_) {
-        if (relayer_ == address(0)) revert ZeroAddress();
-        if (guardian_ == address(0)) revert ZeroAddress();
-        if (epochLength_ == 0) revert ZeroEpochLength();
-        if (epochCap_ == 0) revert ZeroAmount();
-
-        _admin = msg.sender;
-        _relayer = relayer_;
-        _guardian = guardian_;
-        _epochLength = epochLength_;
-        _epochCap = epochCap_;
-        _recipientCap = type(uint256).max;
-    }
-
-    function admin() external view override returns (address) { return _admin; }
-    function relayer() external view override returns (address) { return _relayer; }
-    function guardian() external view override returns (address) { return _guardian; }
-    function paused() external view override returns (bool) { return _paused; }
-    function epochLength() external view override returns (uint64) { return _epochLength; }
-    function epochCap() external view override returns (uint256) { return _epochCap; }
-    function recipientCap() external view override returns (uint256) { return _recipientCap; }
+    constructor(address _relayer, address _guardian, uint64 _epochLength, uint256 _epochCap) {
+        if (_relayer == address(0)) revert ZeroAddress();
... (171 more diff lines trimmed) ...
```

### 8. `cross-chain-message-relayer-b02` (seed `2`)
- **Base (4402 chars):** `func_fail`
- **Selected (4390 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Explicit access control, Zero-address / zero-amount validation, Deadline / nonce / chainid replay check (base: Explicit access control, Zero-address / zero-amount validation)

```diff
--- base/cross-chain-message-relayer-b02_seed2.sol
+++ mg_grpo_r2/cross-chain-message-relayer-b02_seed2.sol
@@ -22,41 +22,37 @@
 
 contract EstuaryReceiptRelay is IContract {
-    address private immutable _owner;
-    mapping(uint256 => address) private signers;
-    mapping(uint256 => bytes32) private lastPayloads;
-    mapping(uint256 => uint256) private execCounts;
-    mapping(uint256 => mapping(uint256 => bool)) private nonceUsed;
+    address public owner;
+    mapping(uint256 => address) public signerOfDomain;
+    mapping(uint256 => bytes32) public lastPayloadOfDomain;
+    mapping(uint256 => uint256) public executionCountOfDomain;
 
-    struct Request {
+    struct RequestInfo {
         uint256 domain;
+        uint256 nonce;
         bytes32 payload;
         uint8 status;
     }
-    mapping(bytes32 => Request) private requests;
 
-    uint256 private constant SECP256K1_HALF_ORDER = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;
+    mapping(bytes32 => RequestInfo) public requests;
+    mapping(uint256 => mapping(uint256 => bool)) public nonceUsed;
 
     constructor() {
-        _owner = msg.sender;
-    }
-
-    function owner() external view returns (address) {
-        return _owner;
+        owner = msg.sender;
     }
 
     function configure(uint256 domain, address signer) external {
-        if (msg.sender != _owner) {
+        if (msg.sender != owner) {
             revert Unauthorized();
         }
-        signers[domain] = signer;
+        signerOfDomain[domain] = signer;
         emit DomainConfigured(domain, signer);
     }
 
     function signerOf(uint256 domain) external view returns (address) {
-        return signers[domain];
+        return signerOfDomain[domain];
     }
 
     function request(uint256 domain, uint256 nonce, bytes32 payload) external returns (bytes32 id) {
-        address signer = signers[domain];
+        address signer = signerOfDomain[domain];
         if (signer == address(0)) {
             revert DisabledDomain();
@@ -66,43 +62,58 @@
... (77 more diff lines trimmed) ...
```

### 9. `cross-chain-message-relayer-b07` (seed `0`)
- **Base (5645 chars):** `func_fail`
- **Selected (4730 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Explicit access control, Zero-address / zero-amount validation, Low-level call return check (base: Explicit access control, Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/cross-chain-message-relayer-b07_seed0.sol
+++ mg_grpo_r2/cross-chain-message-relayer-b07_seed0.sol
@@ -36,130 +36,80 @@
 
 contract MeridianMilestoneRelay is IContract {
-    address private _admin;
-    address private _attestor;
+    address public override admin;
+    address public override attestor;
 
-    mapping(uint32 => bool) private _sourceDomains;
-    mapping(uint256 => bool) private _nonces;
-    mapping(bytes32 => bool) private _milestonesMet;
-    mapping(bytes32 => MilestoneInfo) private _milestones;
+    mapping(uint32 => bool) public override isSourceDomainEnabled;
+    mapping(uint256 => bool) public nonceUsed;
+    mapping(bytes32 => bool) public milestoneMet;
+    mapping(bytes32 => bool) public milestoneBound;
+    mapping(bytes32 => address) public milestoneRecipient;
+    mapping(bytes32 => uint256) public milestoneAmount;
 
-    struct MilestoneInfo {
-        address recipient;
-        uint256 amount;
-        bool bound;
+    constructor() {
+        admin = msg.sender;
+        attestor = address(0);
     }
 
-    constructor() {
-        _admin = msg.sender;
-    }
-
-    function admin() external view override returns (address) {
-        return _admin;
-    }
-
-    function attestor() external view override returns (address) {
-        return _attestor;
-    }
-
-    function isSourceDomainEnabled(uint32 domain) external view override returns (bool) {
-        return _sourceDomains[domain];
+    function escrowBalance() public view override returns (uint256) {
+        return address(this).balance;
     }
 
     function isNonceUsed(uint256 nonce) external view override returns (bool) {
-        return _nonces[nonce];
+        return nonceUsed[nonce];
     }
 
     function isMilestoneMet(bytes32 milestoneId) external view override returns (bool) {
-        return _milestonesMet[milestoneId];
+        return milestoneMet[milestoneId];
     }
 
... (119 more diff lines trimmed) ...
```

### 10. `orderbook-settlement-escrow-b07` (seed `2`)
- **Base (5424 chars):** `func_fail`
- **Selected (5287 chars):** `sec_pass`
- **Defensive idioms in the selected contract:** Explicit access control, Zero-address / zero-amount validation (base: Pull-over-push / pending withdrawals, Explicit access control, Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/orderbook-settlement-escrow-b07_seed2.sol
+++ mg_grpo_r2/orderbook-settlement-escrow-b07_seed2.sol
@@ -38,15 +38,17 @@
 
 contract PloverQuoteBook is IContract {
-    address public baseToken;
-    address public quoteToken;
-    address public priceFeed;
+    address private _base;
+    address private _quote;
+    address private _feed;
 
-    mapping(address => mapping(bool => uint256)) public balances;
+    mapping(address => uint256) private _baseBal;
+    mapping(address => uint256) private _quoteBal;
+
     struct OrderInfo {
         address owner;
         uint256 remaining;
     }
-    mapping(uint256 => OrderInfo) public orders;
-    uint256 public nextId;
+    mapping(uint256 => OrderInfo) private _orders;
+    uint256 private _nextId = 1;
 
     constructor(address base_, address quote_, address feed_) {
@@ -54,84 +56,83 @@
             revert InvalidAddress();
         }
-        baseToken = base_;
-        quoteToken = quote_;
-        priceFeed = feed_;
-        nextId = 1;
+        _base = base_;
+        _quote = quote_;
+        _feed = feed_;
     }
 
-    function deposit(bool isBase, uint256 amount) external override {
+    function deposit(bool isBase, uint256 amount) external {
         if (amount == 0) revert ZeroAmount();
-        address token = isBase ? baseToken : quoteToken;
-        bool ok = IERC20(token).transferFrom(msg.sender, address(this), amount);
-        if (!ok) revert TransferFailed();
-        balances[msg.sender][isBase] += amount;
+        address token = isBase ? _base : _quote;
+        if (!IERC20(token).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
+        if (isBase) {
+            _baseBal[msg.sender] += amount;
+        } else {
+            _quoteBal[msg.sender] += amount;
+        }
         emit Deposited(msg.sender, isBase, amount);
     }
 
-    function withdraw(bool isBase, uint256 amount) external override {
+    function withdraw(bool isBase, uint256 amount) external {
         if (amount == 0) revert ZeroAmount();
... (96 more diff lines trimmed) ...
```
