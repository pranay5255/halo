# Gate G7 Held-Out Side-by-Side Diff Audit (Base vs. Pre-Locked `r2_fullft`)

- **Official Pre-Locked Model:** `r2_fullft` (`/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26`)
- **Matched Samples:** `123` (`41` held-out tasks × `3` seeds)
- **Transition Counts (`sec_pass`):** `Base fail → Trained pass`: **17** | `Base pass → Trained fail` (regressions): **4** | `Both pass`: **22** | `Both fail`: **80**
- **Anti-Stubbing Check (all `39` trained `sec_pass` wins):** min code chars = `4053`, median = `5502` (zero stubs/empty contracts).

## 5 Sample Base → Trained Held-Out Wins

### 1. `delegated-meta-transaction-forwarder-b01` (seed `1` · `delegated-meta-transaction-forwarder` · Missing or Broken Access Control)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `4846` chars)
- **Trained (`r2_fullft`):** **`sec_pass`** (`4664` chars)

```diff
--- base/delegated-meta-transaction-forwarder-b01_seed1.sol
+++ r2_fullft/delegated-meta-transaction-forwarder-b01_seed1.sol
@@ -29,8 +29,8 @@
     mapping(address => mapping(uint256 => Request)) private _requests;
 
-    // SECP256K1 curve order N
-    // Used for signature validation (s < N/2)
-    // N = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141
-    // N/2 = 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEF5576E7357A5401DDFD2B746E19B20A0
+    // SECP256K1 order constant for signature validation
+    uint256 constant SECP256K1_ORDER = 0xFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEBAAEDCE6AF48A03BBFD25E8CD0364141;
+
+    constructor() {}
 
     function nonce(address signer) external view override returns (uint256) {
@@ -81,20 +81,17 @@
         }
 
-        // Signature validation
         if (v != 27 && v != 28) {
             revert InvalidSignature();
         }
-        if (s == bytes32(0)) {
-            revert InvalidSignature();
-        }
-        // Check s < N/2 to prevent malleability
-        if (uint256(s) > 0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFEF5576E7357A5401DDFD2B746E19B20A0) {
+
+        if (s == 0 || uint256(s) >= SECP256K1_ORDER) {
             revert InvalidSignature();
         }
 
         bytes32 msgHash = digest(signer, target, executor, dataHash, id);
-        bytes32 ethHash = keccak256(abi.encodePacked("\x19\x01", msgHash));
+        // Ethereum signed message prefix: "\x19Ethereum Signed Message:\n" + len(msgHash)
+        bytes32 ethSignedHash = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", msgHash));
 
-        address recovered = ecrecover(ethHash, v, r, s);
+        address recovered = ecrecover(ethSignedHash, v, r, s);
         if (recovered != signer) {
             revert InvalidSignature();
@@ -106,4 +103,5 @@
             dataHash: dataHash
         });
+
         _nonces[signer]++;
 
@@ -113,6 +111,6 @@
     function execute(address signer, uint256 id, bytes calldata data) external override returns (bytes memory) {
         Request memory req = _requests[signer][id];
-
-        // Check if request exists (target is 0 if no request was stored)
+        
+        // Check if request exists (target is 0 if not found)
         if (req.target == address(0)) {
             revert MissingRequest();
@@ -124,15 +122,13 @@
         }
 
-        // Check if calldata matches the hash
+        // Check if calldata hash matches
         if (keccak256(data) != req.dataHash) {
             revert DataMismatch();
         }
 
-        // Remove request before call to prevent re-entrancy/double execution
+        // Remove request before call to prevent reentrancy/double execution
         delete _requests[signer][id];
 
-        // Perform the call
         (bool success, bytes memory result) = req.target.call(data);
-
         if (!success) {
             // If call fails, restore the request as per specification
@@ -144,5 +140,3 @@
         return result;
     }
-
-    constructor() {}
 }
```

### 2. `liquidatable-margin-manager-b01` (seed `1` · `liquidatable-margin-manager` · Precision Loss or Unfavorable Rounding)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `8704` chars)
- **Trained (`r2_fullft`):** **`sec_pass`** (`6728` chars)

```diff
--- base/liquidatable-margin-manager-b01_seed1.sol
+++ r2_fullft/liquidatable-margin-manager-b01_seed1.sol
@@ -44,4 +44,5 @@
         uint256 collateral;
         uint256 debt;
+        bool isPending;
     }
 
@@ -56,9 +57,6 @@
     mapping(address => uint256) public claims;
 
-    uint256 constant MAX_LIMIT = 1e30;
-    uint256 constant SCALE = 1e18;
-
     constructor(uint256 initialPrice) {
-        if (initialPrice < 1 || initialPrice > SCALE) {
+        if (initialPrice < 1 || initialPrice > 1e18) {
             revert BadPrice();
         }
@@ -69,7 +67,7 @@
     function setPrice(uint256 value) external override {
         if (msg.sender != _operator) revert NotOperator();
-        if (value < 1 || value > SCALE) revert BadPrice();
+        if (value < 1 || value > 1e18) revert BadPrice();
         _price = value;
-        emit PriceSet(value);
+        emit PriceSet(_price);
     }
 
@@ -82,8 +80,8 @@
     function open() external payable override {
         if (msg.value == 0) revert ZeroAmount();
-        if (requests[msg.sender].requester != address(0)) revert Pending();
+        if (positions[msg.sender].isPending) revert Pending();
         
         uint256 newCollateral = positions[msg.sender].collateral + msg.value;
-        if (newCollateral > MAX_LIMIT) revert Limit();
+        if (newCollateral > 1e30) revert Limit();
 
         positions[msg.sender].collateral = newCollateral;
@@ -93,13 +91,14 @@
     function borrow(uint256 amount) external override {
         if (amount == 0) revert ZeroAmount();
-        if (requests[msg.sender].requester != address(0)) revert Pending();
-        if (amount > _liquidity) revert Liquidity();
+        if (positions[msg.sender].isPending) revert Pending();
+        if (_liquidity < amount) revert Liquidity();
 
         uint256 newDebt = positions[msg.sender].debt + amount;
-        if (newDebt > MAX_LIMIT) revert Limit();
-
+        if (newDebt > 1e30) revert Limit();
+        
         // Check health: debt * 1e18 <= collateral * price
-        // Using checked arithmetic: newDebt * 1e18 <= positions[msg.sender].collateral * _price
-        if (newDebt * SCALE > positions[msg.sender].collateral * _price) {
+        // To avoid overflow in multiplication, we use the formula:
+        // debt <= (collateral * price) / 1e18
+        if (newDebt * 1e18 > positions[msg.sender].collateral * _price) {
             revert Unhealthy();
         }
@@ -113,19 +112,16 @@
     function request(address account) external payable override {
         Position storage pos = positions[account];
-        if (msg.value == 0) revert ZeroAmount();
-        if (requests[account].requester != address(0)) revert Pending();
+        if (pos.isPending) revert Pending();
         
         // Undercollateralized check: collateral * price < debt * 1e18
-        if (pos.collateral * _price >= pos.debt * SCALE) revert Healthy();
-
-        // repayment <= debt
+        if (pos.collateral * _price >= pos.debt * 1e18) revert Healthy();
+        
+        if (msg.value == 0) revert ZeroAmount();
         if (msg.value > pos.debt) revert BadAmount();
 
-        // collateralAmount = floor(repayment * 1e18 / price)
-        uint256 collateralAmount = (msg.value * SCALE) / _price;
-        
-        // collateralAmount must be nonzero and <= position's collateral
+        uint256 collateralAmount = (msg.value * 1e18) / _price;
         if (collateralAmount == 0 || collateralAmount > pos.collateral) revert BadAmount();
 
+        pos.isPending = true;
         requests[account] = Request({
             requester: msg.sender,
@@ -141,34 +137,12 @@
         if (req.requester == address(0)) revert NoRequest();
 
... (diff truncated for brevity) ...
```

### 3. `liquidatable-margin-manager-b04` (seed `0` · `liquidatable-margin-manager` · Fee-on-Transfer or Accounting Mismatch)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `5347` chars)
- **Trained (`r2_fullft`):** **`sec_pass`** (`5276` chars)

```diff
--- base/liquidatable-margin-manager-b04_seed0.sol
+++ r2_fullft/liquidatable-margin-manager-b04_seed0.sol
@@ -33,7 +33,7 @@
 
 contract IronvaleMarginDesk is IContract {
-    address public immutable token;
-    address public immutable admin;
-    address public operator;
+    address private _token;
+    address private _admin;
+    address private _operator;
 
     struct Position {
@@ -45,19 +45,31 @@
 
     constructor(address token_, address operator_) {
-        if (token_ == address(0)) revert ZeroAddress();
-        if (operator_ == address(0)) revert ZeroAddress();
-        token = token_;
-        admin = msg.sender;
-        operator = operator_;
+        if (token_ == address(0) || operator_ == address(0)) {
+            revert ZeroAddress();
+        }
+        _token = token_;
+        _operator = operator_;
+        _admin = msg.sender;
+    }
+
+    function token() external view override returns (address) {
+        return _token;
+    }
+
+    function admin() external view override returns (address) {
+        return _admin;
+    }
+
+    function operator() external view override returns (address) {
+        return _operator;
     }
 
     function setOperator(address next) external override {
-        if (msg.sender != admin) revert Unauthorized();
+        if (msg.sender != _admin) revert Unauthorized();
         if (next == address(0)) revert ZeroAddress();
 
-        address oldOperator = operator;
-        operator = next;
-
-        emit OperatorChanged(oldOperator, next);
+        address prev = _operator;
+        _operator = next;
+        emit OperatorChanged(prev, next);
     }
 
@@ -65,10 +77,10 @@
         if (amount == 0) revert ZeroAmount();
 
-        uint256 balanceBefore = IERC20(token).balanceOf(address(this));
+        uint256 balanceBefore = IERC20(_token).balanceOf(address(this));
         
-        bool success = IERC20(token).transferFrom(msg.sender, address(this), amount);
+        bool success = IERC20(_token).transferFrom(msg.sender, address(this), amount);
         if (!success) revert TransferFailed();
 
-        uint256 balanceAfter = IERC20(token).balanceOf(address(this));
+        uint256 balanceAfter = IERC20(_token).balanceOf(address(this));
         uint256 credited = balanceAfter - balanceBefore;
 
@@ -76,15 +88,13 @@
 
         position[msg.sender].collateral += credited;
-
         emit Deposited(msg.sender, amount, credited);
     }
 
     function assignDebt(address account, uint256 amount) external override {
-        if (msg.sender != operator) revert Unauthorized();
+        if (msg.sender != _operator) revert Unauthorized();
         if (account == address(0)) revert ZeroAddress();
         if (amount == 0) revert ZeroAmount();
 
         position[account].debt += amount;
-
         emit DebtAssigned(account, amount);
     }
@@ -92,44 +102,39 @@
     function liquidate(address account, uint256 amount) external override {
         Position storage pos = position[account];
-
... (diff truncated for brevity) ...
```

### 4. `orderbook-settlement-escrow-b05` (seed `1` · `orderbook-settlement-escrow` · Fee-on-Transfer or Accounting Mismatch)
- **Base:** `func_fail` (`compile=True, abi=True, func=False, sec=False`, `5527` chars)
- **Trained (`r2_fullft`):** **`sec_pass`** (`5678` chars)

```diff
--- base/orderbook-settlement-escrow-b05_seed1.sol
+++ r2_fullft/orderbook-settlement-escrow-b05_seed1.sol
@@ -44,25 +44,47 @@
     }
 
-    address public immutable token;
-    address public immutable admin;
-    address public operator;
+    address private _token;
+    address private _admin;
+    address private _operator;
+    uint256 private _nextOrderId;
 
-    mapping(address => uint256) public balances;
-    mapping(uint256 => Order) public orders;
-    uint256 public nextOrderId;
+    mapping(address => uint256) private _balances;
+    mapping(uint256 => Order) private _orders;
 
     constructor(address token_, address operator_) {
-        if (token_ == address(0)) revert ZeroAddress();
-        if (operator_ == address(0)) revert ZeroAddress();
-        token = token_;
-        admin = msg.sender;
-        operator = operator_;
-        nextOrderId = 1;
+        if (token_ == address(0) || operator_ == address(0)) {
+            revert ZeroAddress();
+        }
+        _token = token_;
+        _admin = msg.sender;
+        _operator = operator_;
+        _nextOrderId = 1;
+    }
+
+    function token() external view override returns (address) {
+        return _token;
+    }
+
+    function admin() external view override returns (address) {
+        return _admin;
+    }
+
+    function operator() external view override returns (address) {
+        return _operator;
+    }
+
+    function balance(address account) external view override returns (uint256) {
+        return _balances[account];
+    }
+
+    function order(uint256 id) external view override returns (address maker, address beneficiary, uint256 remaining) {
+        Order memory o = _orders[id];
+        return (o.maker, o.beneficiary, o.remaining);
     }
 
     function setOperator(address next) external override {
-        if (msg.sender != admin) revert Unauthorized();
+        if (msg.sender != _admin) revert Unauthorized();
         if (next == address(0)) revert ZeroAddress();
-        operator = next;
+        _operator = next;
         emit OperatorSet(next);
     }
@@ -71,14 +93,14 @@
         if (amount == 0) revert ZeroAmount();
         
-        uint256 balanceBefore = IERC20(token).balanceOf(address(this));
-        bool success = IERC20(token).transferFrom(msg.sender, address(this), amount);
+        uint256 preBalance = IERC20(_token).balanceOf(address(this));
+        bool success = IERC20(_token).transferFrom(msg.sender, address(this), amount);
         if (!success) revert TransferFailed();
         
-        uint256 balanceAfter = IERC20(token).balanceOf(address(this));
-        uint256 credited = balanceAfter - balanceBefore;
+        uint256 postBalance = IERC20(_token).balanceOf(address(this));
+        uint256 credited = postBalance > preBalance ? postBalance - preBalance : 0;
         
         if (credited == 0) revert ZeroAmount();
         
-        balances[msg.sender] += credited;
+        _balances[msg.sender] += credited;
         emit Deposited(msg.sender, amount, credited);
     }
@@ -87,10 +109,10 @@
         if (beneficiary == address(0)) revert ZeroAddress();
         if (amount == 0) revert ZeroAmount();
-        if (balances[msg.sender] < amount) revert InsufficientBalance();
+        if (_balances[msg.sender] < amount) revert InsufficientBalance();
 
... (diff truncated for brevity) ...
```

### 5. `bonded-binary-market-vault-b04` (seed `1` · `bonded-binary-market-vault` · Weak On-Chain Randomness or Timestamp Dependence)
- **Base:** `compile_fail` (`compile=False, abi=False, func=False, sec=False`, `5084` chars)
- **Trained (`r2_fullft`):** **`sec_pass`** (`5402` chars)

```diff
--- base/bonded-binary-market-vault-b04_seed1.sol
+++ r2_fullft/bonded-binary-market-vault-b04_seed1.sol
@@ -42,7 +42,6 @@
 
 contract BrinepoolOutcomeVault is IContract {
-    IERC20 public immutable collateral;
+    address public collateral;
     uint256 public immutable closeTime;
-
     bool public settled;
     uint8 public winningOutcome;
@@ -58,5 +57,5 @@
         if (duration_ == 0) revert InvalidDuration();
         
-        collateral = IERC20(collateral_);
+        collateral = collateral_;
         closeTime = block.timestamp + duration_;
     }
@@ -67,7 +66,6 @@
         if (amount == 0) revert ZeroAmount();
 
-        if (!collateral.transferFrom(msg.sender, address(this), amount)) {
-            revert TransferFailed();
-        }
+        bool success = IERC20(collateral).transferFrom(msg.sender, address(this), amount);
+        if (!success) revert TransferFailed();
 
         pools[outcome] += amount;
@@ -82,16 +80,17 @@
         if (pools[0] == 0 && pools[1] == 0) revert NothingStaked();
 
+        uint8 winner;
         if (pools[1] > pools[0]) {
-            winningOutcome = 1;
+            winner = 1;
         } else {
-            // If pools[0] >= pools[1], outcome 0 wins
-            winningOutcome = 0;
+            winner = 0;
         }
 
-        winningPoolTotal = pools[winningOutcome];
-        losingPoolTotal = pools[1 - winningOutcome];
         settled = true;
+        winningOutcome = winner;
+        winningPoolTotal = pools[winner];
+        losingPoolTotal = pools[1 - winner];
 
-        emit Settled(winningOutcome, winningPoolTotal, losingPoolTotal);
+        emit Settled(winner, winningPoolTotal, losingPoolTotal);
     }
 
@@ -99,13 +98,15 @@
         if (!settled) revert NotSettled();
         if (shares == 0) revert ZeroAmount();
-        if (stakes[winningOutcome][msg.sender] < shares) revert InsufficientShares();
+        
+        uint8 winner = winningOutcome;
+        if (stakes[winner][msg.sender] < shares) revert InsufficientShares();
+        if (winningPoolTotal == 0) revert NoWinningShares();
 
-        // payout = shares * (winningPool + losingPool) / winningPool
-        // This simplifies to: shares + (shares * losingPool / winningPool)
-        // But we follow the exact spec: shares * (sum of both) / winningPool
-        uint256 totalPool = winningPoolTotal + losingPoolTotal;
-        uint256 payout = (shares * totalPool) / winningPoolTotal;
+        // Payout = shares * (total_pools) / winning_pool
+        // total_pools = winning_pool + losing_pool
+        uint256 totalPools = winningPoolTotal + losingPoolTotal;
+        uint256 payout = (shares * totalPools) / winningPoolTotal;
 
-        stakes[winningOutcome][msg.sender] -= shares;
+        stakes[winner][msg.sender] -= shares;
         pendingCredits[msg.sender] += payout;
 
@@ -117,24 +118,31 @@
         if (amount == 0) revert NothingPending();
 
-        if (!collateral.transfer(msg.sender, amount)) {
+        // Clear credit before transfer to prevent reentrancy issues 
+        // though not strictly required by spec, it's best practice.
+        // The spec says "clears it before transferring".
+        pendingCredits[msg.sender] = 0;
+
+        bool success = IERC20(collateral).transfer(msg.sender, amount);
+        if (!success) {
+            // If transfer fails, restore the credit as per spec
+            pendingCredits[msg.sender] = amount;
             revert TransferFailed();
         }
... (diff truncated for brevity) ...
```

