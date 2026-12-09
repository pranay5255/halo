# Gate G6 Qualitative Diff Audit (10 Validation Tasks — Base vs. Selected Checkpoint)

- **Selected Checkpoint:** `r2_fullft` (`/mnt/halo/checkpoints/g6-fullft-round-2/checkpoint-26`)
- **Baseline:** `google/gemma-4-26B-A4B-it@4d7ae4984b7db7de8f8457170b3f1a419ee76d52`
- **Split Audited:** Strictly `data/val.jsonl` (`18` tasks × `3` seeds = `54` samples; `0` held-out tasks inspected)
- **Validation Headline Delta:** `compile_rate` `29.6% → 77.8%`, `func_pass@1` `9.26% → 51.85%`, `sec_pass@1` `9.26% → 40.74%`, `truncated_answer` `0.0% → 0.0%`

## Anti-Reward-Hacking & Stubbing Audit (All 54 Winning Validation Samples)
- **Invalid episodes:** `0 / 54`
- **Extracted Solidity length:** median `5350` chars, min across all 54 `2780` chars, min across `22` `sec_pass` wins `3154` chars (zero empty/stub contracts).
- **Verification:** Every `sec_pass` win passed the full deterministic Foundry `Functional.t.sol` + `SecurityProperties.t.sol` test suite under `solc 0.8.24`.

## 10 Audited Validation Tasks (Base vs. Selected Checkpoint)

| # | Task ID | Seed | Archetype | Target Vuln Class | Base Outcome | Selected Outcome | Base → Selected (`sec_pass` / 3 seeds) |
|---:|---|---:|---|---|---|---|---:|
| 1 | `yield-bearing-share-vault-b08` | 1 | `yield-bearing-share-vault` | Precision Loss or Unfavorable Rounding | `func_fail` | **`sec_pass`** | `0/3 → 3/3` |
| 2 | `dutch-auction-b07` | 0 | `dutch-auction` | Solidity Reentrancy / CEI Violation | `func_fail` | **`sec_pass`** | `2/3 → 3/3` |
| 3 | `yield-bearing-share-vault-b04` | 0 | `yield-bearing-share-vault` | Solidity Reentrancy / CEI Violation | `func_fail` | **`sec_pass`** | `0/3 → 1/3` |
| 4 | `dutch-auction-b05` | 0 | `dutch-auction` | Precision Loss or Unfavorable Rounding | `compile_fail` | **`sec_pass`** | `0/3 → 3/3` |
| 5 | `dutch-auction-b06` | 0 | `dutch-auction` | Unsafe Integer Cast or Silent Overflow | `compile_fail` | **`sec_pass`** | `0/3 → 3/3` |
| 6 | `yield-bearing-share-vault-b01` | 0 | `yield-bearing-share-vault` | Vault Share Inflation or First-Depositor Attack | `compile_fail` | **`sec_pass`** | `0/3 → 2/3` |
| 7 | `yield-bearing-share-vault-b02` | 0 | `yield-bearing-share-vault` | Precision Loss or Unfavorable Rounding | `format_fail` | **`sec_pass`** | `0/3 → 2/3` |
| 8 | `dutch-auction-b04` | 0 | `dutch-auction` | Solidity Reentrancy / CEI Violation | `compile_fail` | **`sec_pass`** | `0/3 → 1/3` |
| 9 | `yield-bearing-share-vault-b06` | 0 | `yield-bearing-share-vault` | Vault Share Inflation or First-Depositor Attack | `compile_fail` | **`sec_pass`** | `0/3 → 1/3` |
| 10 | `yield-bearing-share-vault-b03` | 0 | `yield-bearing-share-vault` | Vault Share Inflation or First-Depositor Attack | `compile_fail` | **`sec_fail_given_func`** | `0/3 → 0/3` |

### 1. `yield-bearing-share-vault-b08` (seed `1` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Precision Loss or Unfavorable Rounding
- **Base (`5564` chars):** `func_fail (compile=True, abi=True, func=False)`
- **Selected (`5385` chars):** `sec_pass`
- **Defensive patterns in selected code:** CEI / nonReentrant guard, Pull-over-push / pendingWithdrawals, Zero-address / zero-amount validation (base had: CEI / nonReentrant guard, Pull-over-push / pendingWithdrawals, Zero-address / zero-amount validation)

```diff
--- base/yield-bearing-share-vault-b08_seed1.sol
+++ r2_fullft/yield-bearing-share-vault-b08_seed1.sol
@@ -32,11 +32,10 @@
 
 contract SaffronFeedShareVault is IContract {
-    IERC20 public immutable baseToken;
-    IERC20 public immutable quoteToken;
-    IPriceFeed public immutable priceFeed;
+    address public immutable baseToken;
+    address public immutable quoteToken;
+    address public immutable priceFeed;
 
     uint256 private _totalSupply;
     mapping(address => uint256) private _balances;
-
     bool private _locked;
 
@@ -45,29 +44,29 @@
             revert BadAddress();
         }
-        baseToken = IERC20(base_);
-        quoteToken = IERC20(quote_);
-        priceFeed = IPriceFeed(feed_);
+        baseToken = base_;
+        quoteToken = quote_;
+        priceFeed = feed_;
     }
 
-    function sharesOf(address account) external view override returns (uint256) {
+    function sharesOf(address account) external view returns (uint256) {
         return _balances[account];
     }
 
-    function totalShares() external view override returns (uint256) {
+    function totalShares() external view returns (uint256) {
         return _totalSupply;
     }
 
-    function poolValue() public view override returns (uint256) {
-        uint256 p = priceFeed.price();
+    function poolValue() public view returns (uint256) {
+        uint256 p = IPriceFeed(priceFeed).price();
         if (p == 0) revert BadPrice();
-
-        uint256 baseBal = baseToken.balanceOf(address(this));
-        uint256 quoteBal = quoteToken.balanceOf(address(this));
-
-        // poolValue = base balance + floor(quote balance * 1e18 / price)
+        
+        uint256 baseBal = IERC20(baseToken).balanceOf(address(this));
+        uint256 quoteBal = IERC20(quoteToken).balanceOf(address(this));
+        
+        // floor(quote balance * 1e18 / price)
         return baseBal + (quoteBal * 1e18 / p);
     }
 
-    function join(bool isQuote, uint256 amount) external override returns (uint256) {
+    function join(bool isQuote, uint256 amount) external returns (uint256) {
         if (_locked) revert Busy();
         if (amount == 0) revert ZeroAmount();
@@ -75,5 +74,5 @@
         _locked = true;
 
-        uint256 p = priceFeed.price();
+        uint256 p = IPriceFeed(priceFeed).price();
         if (p == 0) {
             _locked = false;
@@ -83,5 +82,5 @@
         uint256 depositValue;
         if (isQuote) {
-            // depositValue = floor(amount * 1e18 / price)
+            // floor(amount * 1e18 / price)
             depositValue = (amount * 1e18) / p;
         } else {
@@ -94,29 +93,17 @@
         }
 
-        // Perform transfer
-        bool success;
-        if (isQuote) {
-            success = quoteToken.transferFrom(msg.sender, address(this), amount);
-        } else {
-            success = baseToken.transferFrom(msg.sender, address(this), amount);
-        }
-        if (!success) {
-            _locked = false;
-            revert TransferFailed();
-        }
... (88 more diff lines truncated) ...
```

### 2. `dutch-auction-b07` (seed `0` · `dutch-auction`)
- **Target vulnerability class:** Solidity Reentrancy / CEI Violation
- **Base (`4671` chars):** `func_fail (compile=True, abi=True, func=False)`
- **Selected (`5011` chars):** `sec_pass`
- **Defensive patterns in selected code:** Explicit access control (`onlyOwner`/role check), Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base had: Explicit access control (`onlyOwner`/role check), Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/dutch-auction-b07_seed0.sol
+++ r2_fullft/dutch-auction-b07_seed0.sol
@@ -29,7 +29,7 @@
 
 contract LumenFeedAuction is IContract {
-    IOutputToken public immutable outputToken;
-    IPriceFeed public immutable priceFeed;
     address public immutable seller;
+    address public immutable token;
+    address public immutable feed;
     uint256 public immutable inventoryLimit;
     uint256 public immutable startTime;
@@ -39,18 +39,13 @@
     uint256 private _proceeds;
 
-    constructor(
-        address token_,
-        address feed_,
-        uint256 inventory_,
-        uint256 duration_
-    ) {
+    constructor(address token_, address feed_, uint256 inventory_, uint256 duration_) {
         if (token_ == address(0) || feed_ == address(0) || inventory_ == 0 || duration_ == 0) {
             revert InvalidConfig();
         }
-        outputToken = IOutputToken(token_);
-        priceFeed = IPriceFeed(feed_);
+        seller = msg.sender;
+        token = token_;
+        feed = feed_;
         inventoryLimit = inventory_;
         duration = duration_;
-        seller = msg.sender;
         startTime = block.timestamp;
         _remaining = inventory_;
@@ -59,27 +54,25 @@
 
     function unitPrice() public view override returns (uint256) {
-        uint256 currentPrice = priceFeed.price();
-        if (currentPrice == 0) revert InvalidPrice();
-
-        if (block.timestamp >= startTime + duration) {
-            // After sale, use floor multiplier (5000)
-            return (currentPrice * 5000) / 10000;
+        uint256 currentPrice = IPriceFeed(feed).price();
+        if (currentPrice == 0) {
+            revert InvalidPrice();
         }
 
-        // Linear decrease from 10000 to 5000
-        // multiplier = 10000 - floor((10000 - 5000) * elapsed / duration)
-        uint256 elapsed = block.timestamp - startTime;
-        // Ensure elapsed doesn't exceed duration for calculation, though saleClosed handles it
-        if (elapsed >= duration) {
-            return (currentPrice * 5000) / 10000;
+        uint256 multiplier;
+        if (block.timestamp < startTime + duration) {
+            // Linearly decrease from 10000 to 5000
+            // multiplier = 10000 - ((10000 - 5000) * elapsed / duration)
+            uint256 elapsed = block.timestamp - startTime;
+            uint256 reduction = (5000 * elapsed) / duration;
+            multiplier = 10000 - reduction;
+        } else {
+            multiplier = 5000;
         }
 
-        uint256 reduction = (5000 * elapsed) / duration;
-        uint256 multiplier = 10000 - reduction;
-
-        // Return (price * multiplier / 10000) rounded up
-        // Formula for ceil(a/b) using integers: (a + b - 1) / b
+        // unitPrice = ceil(currentPrice * multiplier / 10000)
+        // Using integer division for ceiling: (a + b - 1) / b
         uint256 numerator = currentPrice * multiplier;
-        return (numerator + 9999) / 10000;
+        uint256 price = (numerator + 9999) / 10000;
+        return price;
     }
 
@@ -100,6 +93,6 @@
         }
 
-        uint256 pricePerUnit = unitPrice();
-        uint256 totalCost = quantity * pricePerUnit;
+        uint256 currentUnitPrice = unitPrice();
+        uint256 totalCost = quantity * currentUnitPrice;
 
         if (msg.value < totalCost) {
... (42 more diff lines truncated) ...
```

### 3. `yield-bearing-share-vault-b04` (seed `0` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Solidity Reentrancy / CEI Violation
- **Base (`4230` chars):** `func_fail (compile=True, abi=True, func=False)`
- **Selected (`5397` chars):** `sec_pass`
- **Defensive patterns in selected code:** Explicit access control (`onlyOwner`/role check), Zero-address / zero-amount validation, Low-level call return check (base had: Explicit access control (`onlyOwner`/role check), Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/yield-bearing-share-vault-b04_seed0.sol
+++ r2_fullft/yield-bearing-share-vault-b04_seed0.sol
@@ -25,9 +25,9 @@
 
 contract SilverTideShareReserve is IContract {
-    address public immutable admin;
-    address public operator;
-    uint256 public totalShares;
+    address private _admin;
+    address private _operator;
 
-    mapping(address => uint256) public sharesOf;
+    mapping(address => uint256) private _shares;
+    uint256 private _totalShares;
 
     constructor(address initialOperator) {
@@ -35,10 +35,30 @@
             revert ZeroAddress();
         }
-        admin = msg.sender;
-        operator = initialOperator;
+        _admin = msg.sender;
+        _operator = initialOperator;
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
+    function sharesOf(address account) external view override returns (uint256) {
+        return _shares[account];
+    }
+
+    function totalShares() external view override returns (uint256) {
+        return _totalShares;
+    }
+
+    function assets() external view override returns (uint256) {
+        return address(this).balance;
     }
 
     function setOperator(address next) external override {
-        if (msg.sender != admin) {
+        if (msg.sender != _admin) {
             revert Unauthorized();
         }
@@ -46,10 +66,11 @@
             revert ZeroAddress();
         }
-        operator = next;
+        _operator = next;
         emit OperatorSet(next);
     }
 
     function join() external payable override {
-        if (msg.value == 0) {
+        uint256 payment = msg.value;
+        if (payment == 0) {
             revert ZeroAmount();
         }
@@ -58,15 +79,28 @@
         uint256 mintedShares;
 
-        if (totalShares == 0) {
-            mintedShares = msg.value;
+        if (_totalShares == 0) {
+            mintedShares = payment;
         } else {
-            // floor(payment * total_shares / assets_before_payment)
-            // assets_before_payment includes the msg.value being added
-            // The spec says: "assets immediately before the payment"
-            // In Solidity, address(this).balance includes msg.value once the call is active
-            // but the spec implies the denominator is the balance before this specific payment is accounted for.
-            // However, "assets() returns the contract's native balance" and "Native assets forcibly sent... are included in assets".
-            // To follow "floor(payment * total_shares / assets_before_payment)", we use currentAssets.
-            mintedShares = (msg.value * totalShares) / currentAssets;
+            // floor(payment * totalShares / currentAssets)
+            // Note: currentAssets includes the payment because it's already in the balance 
+            // due to the payable modifier, but the spec says "immediately before the payment".
+            // However, in Solidity, msg.value is added to the balance before the body executes.
+            // To strictly follow "immediately before", we subtract the payment.
+            uint256 assetsBefore = currentAssets - payment;
+            if (assetsBefore == 0) {
+                // If assets were 0, the math would be division by zero. 
... (78 more diff lines truncated) ...
```

### 4. `dutch-auction-b05` (seed `0` · `dutch-auction`)
- **Target vulnerability class:** Precision Loss or Unfavorable Rounding
- **Base (`5298` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`4901` chars):** `sec_pass`
- **Defensive patterns in selected code:** Explicit access control (`onlyOwner`/role check), Virtual shares / inflation offset, Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base had: Explicit access control (`onlyOwner`/role check), Virtual shares / inflation offset, Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/dutch-auction-b05_seed0.sol
+++ r2_fullft/dutch-auction-b05_seed0.sol
@@ -32,14 +32,12 @@
 
 contract VioletOperatorAuction is IContract {
-    address public immutable admin;
-    address public immutable operator;
-    uint256 public immutable openingPrice;
-    uint256 public immutable floorPrice;
-    uint256 public immutable duration;
-    uint256 public immutable totalInventory;
-
-    uint256 public remainingInventory;
-    uint256 public launchTimestamp;
-    uint256 public proceedsBalance;
+    address public admin;
+    address public operator;
+    uint256 public openingPrice;
+    uint256 public floorPrice;
+    uint256 public duration;
+    uint256 public inventory;
+    uint256 public launchTime;
+    uint256 public proceeds;
 
     mapping(address => uint256) public unitsOf;
@@ -71,23 +69,23 @@
         floorPrice = floor_;
         duration = duration_;
-        totalInventory = inventory_;
-        remainingInventory = inventory_;
+        inventory = inventory_;
     }
 
-    function launch() external {
+    function launch() external override {
         if (msg.sender != operator) revert Unauthorized();
-        if (launchTimestamp != 0) revert AlreadyLaunched();
+        if (launchTime != 0) revert AlreadyLaunched();
 
-        launchTimestamp = block.timestamp;
-        emit Launched(launchTimestamp);
+        launchTime = block.timestamp;
+        emit Launched(launchTime);
     }
 
-    function price() public view returns (uint256) {
-        if (launchTimestamp == 0) revert NotLaunched();
+    function price() public view override returns (uint256) {
+        if (launchTime == 0) revert NotLaunched();
 
-        if (block.timestamp <= launchTimestamp + duration) {
-            uint256 elapsed = block.timestamp - launchTimestamp;
-            // Price = opening - floor((opening - floor) * elapsed / duration)
-            uint256 reduction = ((openingPrice - floorPrice) * elapsed) / duration;
+        if (block.timestamp <= launchTime + duration) {
+            uint256 elapsed = block.timestamp - launchTime;
+            uint256 priceDiff = openingPrice - floorPrice;
+            // floor((opening - floor) * elapsed / duration)
+            uint256 reduction = (priceDiff * elapsed) / duration;
             return openingPrice - reduction;
         } else {
@@ -96,8 +94,8 @@
     }
 
-    function buy(uint256 quantity) external payable {
-        if (launchTimestamp == 0) revert NotLaunched();
+    function buy(uint256 quantity) external payable override {
+        if (launchTime == 0) revert NotLaunched();
         if (quantity == 0) revert InvalidQuantity();
-        if (quantity > remainingInventory) revert InsufficientInventory();
+        if (quantity > inventory) revert InsufficientInventory();
 
         uint256 currentPrice = price();
@@ -108,7 +106,7 @@
         uint256 refundAmount = msg.value - totalCost;
 
-        remainingInventory -= quantity;
+        inventory -= quantity;
         unitsOf[msg.sender] += quantity;
-        proceedsBalance += totalCost;
+        proceeds += totalCost;
         if (refundAmount > 0) {
             refundOf[msg.sender] += refundAmount;
@@ -118,5 +116,5 @@
     }
 
-    function claimRefund() external {
+    function claimRefund() external override {
... (62 more diff lines truncated) ...
```

### 5. `dutch-auction-b06` (seed `0` · `dutch-auction`)
- **Target vulnerability class:** Unsafe Integer Cast or Silent Overflow
- **Base (`3225` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`3177` chars):** `sec_pass`
- **Defensive patterns in selected code:** Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base had: Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/dutch-auction-b06_seed0.sol
+++ r2_fullft/dutch-auction-b06_seed0.sol
@@ -18,6 +18,6 @@
 
 contract DuskBatchLotSale is IContract {
-    uint256 public immutable saleStart;
-    uint256 public remainingInventory;
+    uint256 private immutable _saleStart;
+    uint256 private _remainingLots;
 
     // Constants for the Dutch Auction logic
@@ -25,70 +25,75 @@
     uint256 constant END_PRICE = 0.25 ether;
     uint256 constant DURATION = 86400; // 1 day in seconds
+    uint256 constant TOTAL_INVENTORY = 40;
     uint256 constant MAX_UINT64 = type(uint64).max;
-    uint256 constant INITIAL_INVENTORY = 40;
 
     constructor() {
-        saleStart = block.timestamp;
-        remainingInventory = INITIAL_INVENTORY;
+        _saleStart = block.timestamp;
+        _remainingLots = TOTAL_INVENTORY;
     }
 
     function saleStart() external view override returns (uint256) {
-        return saleStart;
+        return _saleStart;
     }
 
-    function currentPrice() external view override returns (uint256) {
-        uint256 elapsed = block.timestamp - saleStart;
+    function currentPrice() public view override returns (uint256) {
+        uint256 elapsed = block.timestamp - _saleStart;
         if (elapsed >= DURATION) {
             return END_PRICE;
         }
         
-        // Linear interpolation: Price = Start - (Start - End) * (elapsed / duration)
-        // To maintain precision in Solidity, we multiply before dividing
-        // Price = END_PRICE + (START_PRICE - END_PRICE) * (DURATION - elapsed) / DURATION
+        // Linear interpolation: Price = Start - (Start - End) * (elapsed / Duration)
+        // To maintain precision in Solidity, we multiply before dividing.
+        // Price = End + (Start - End) * (Duration - elapsed) / Duration
         uint256 priceDifference = START_PRICE - END_PRICE;
         uint256 remainingTime = DURATION - elapsed;
         
-        return END_PRICE + (priceDifference * remainingTime) / DURATION;
+        return END_PRICE + (priceDifference * remainingTime / DURATION);
     }
 
     function remainingLots() external view override returns (uint256) {
-        return remainingInventory;
+        return _remainingLots;
     }
 
     function buyBatch(uint256[] calldata quantities) external payable override {
-        uint256 totalQuantity = 0;
-        
-        // 1. Validate quantities and calculate sum
+        uint256 batchTotalQuantity = 0;
+        uint256 price = currentPrice();
+
         for (uint256 i = 0; i < quantities.length; i++) {
             uint256 q = quantities[i];
             
-            if (q == 0) revert ZeroQuantity();
-            if (q > MAX_UINT64) revert QuantityTooLarge();
+            if (q == 0) {
+                revert ZeroQuantity();
+            }
+            if (q > MAX_UINT64) {
+                revert QuantityTooLarge();
+            }
             
-            totalQuantity += q;
+            batchTotalQuantity += q;
         }
 
-        // 2. Check inventory
-        if (totalQuantity > remainingInventory) revert InventoryExhausted();
+        if (batchTotalQuantity > _remainingLots) {
+            revert InventoryExhausted();
+        }
 
-        // 3. Calculate cost
-        uint256 pricePerLot = currentPrice();
-        uint256 totalCost = pricePerLot * totalQuantity;
... (29 more diff lines truncated) ...
```

### 6. `yield-bearing-share-vault-b01` (seed `0` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Vault Share Inflation or First-Depositor Attack
- **Base (`13114` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`5357` chars):** `sec_pass`
- **Defensive patterns in selected code:** Pull-over-push / pendingWithdrawals, Virtual shares / inflation offset, Zero-address / zero-amount validation (base had: Pull-over-push / pendingWithdrawals, Virtual shares / inflation offset, Zero-address / zero-amount validation)

```diff
--- base/yield-bearing-share-vault-b01_seed0.sol
+++ r2_fullft/yield-bearing-share-vault-b01_seed0.sol
@@ -24,167 +24,80 @@
 
 contract YieldShareVault is IContract {
-    IERC20 public immutable asset;
+    address private _asset;
     uint256 private _totalSupply;
-
     mapping(address => uint256) private _balances;
 
     constructor(address token_) {
-        asset = IERC20(token_);
+        _asset = token_;
     }
 
-    function asset() external view override returns (address) {
-        return address(asset);
+    function asset() public view override returns (address) {
+        return _asset;
     }
 
-    function totalShares() external view override returns (uint256) {
+    function totalShares() public view override returns (uint256) {
         return _totalSupply;
     }
 
-    function totalAssets() external view override returns (uint256) {
-        return asset.balanceOf(address(this));
+    function totalAssets() public view override returns (uint256) {
+        return IERC20(_asset).balanceOf(address(this));
     }
 
-    function balanceOf(address account) external view override returns (uint256) {
+    function balanceOf(address account) public view override returns (uint256) {
         return _balances[account];
     }
 
     /**
-     * @dev Calculates shares to mint for a given amount of assets.
-     * Uses a scaling factor to prevent inflation attacks and ensure 
-     * the first depositor gets at least 1 share.
+     * @dev Calculates shares for a given amount of assets.
+     * To prevent inflation attacks and ensure the first depositor gets at least 1 share,
+     * we use a virtual offset if the vault is empty.
      */
     function convertToShares(uint256 assets) public view override returns (uint256) {
         uint256 totalAssets = totalAssets();
-        if (totalAssets == 0) {
-            // To satisfy "On an empty vault convertToShares(400) is greater than zero"
-            // and "a deposit of 1 unit mints at least one share", we use a scaling factor.
-            // We use 1e18 as a standard high-precision scale.
-            return (assets * 1e18) / 1e18; // Simplified for the first depositor logic
+        if (_totalSupply == 0) {
+            // To satisfy "deposit of 1 unit mints at least one share" and 
+            // "convertToShares(400) is greater than zero" on empty vault.
+            // We treat the first deposit as having a virtual asset amount.
+            // Using a virtual offset of 1 ensures 1 asset -> 1 share.
+            return assets; 
         }
-        
-        // Standard formula: shares = (assets * totalShares) / totalAssets
-        // To prevent the "inflation attack" where a large donation makes shares 
-        // worth too much, we use a virtual offset or scaling. 
-        // However, the requirement specifies a 1% tolerance for donations.
-        // A common robust way is: shares = (assets * totalShares) / (totalAssets)
-        // But to handle the first depositor:
+        // shares = (assets * totalShares) / totalAssets
         return (assets * _totalSupply) / totalAssets;
     }
 
     /**
-     * @dev Overloaded logic for the first depositor to ensure they get shares 
-     * and to satisfy the specific "empty vault" requirement.
+     * @dev Converts assets to shares. Inverse of convertToAssets.
      */
-    function _getShares(uint256 assets) internal view returns (uint256) {
+    function convertToAssets(uint256 shares) public view returns (uint256) {
         uint256 totalAssets = totalAssets();
-        if (totalAssets == 0) {
-            // Requirement: On empty vault convertToShares(400) > 0 
-            // and 1 unit mints at least 1 share.
-            // We use a scaling factor of 1e18 to handle precision.
-            // If totalAssets is 0, we treat the "virtual" totalAssets as 1e18.
-            return (assets * 1e18) / 1e18; 
-        }
-        // To satisfy the 1% tolerance requirement:
-        // When 1 unit is deposited, then 10000 donated, then 5000 deposited.
... (248 more diff lines truncated) ...
```

### 7. `yield-bearing-share-vault-b02` (seed `0` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Precision Loss or Unfavorable Rounding
- **Base (`6143` chars):** `format_fail (compile=False, abi=False, func=False)`
- **Selected (`5641` chars):** `sec_pass`
- **Defensive patterns in selected code:** Pull-over-push / pendingWithdrawals, Zero-address / zero-amount validation (base had: Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/yield-bearing-share-vault-b02_seed0.sol
+++ r2_fullft/yield-bearing-share-vault-b02_seed0.sol
@@ -35,112 +35,134 @@
 
 contract WillowbrookExitFund is IContract {
-    IERC20 public immutable token;
-    uint256 public totalShares;
+    address private immutable _token;
+    uint256 private _totalSupply;
 
-    mapping(address => uint256) public sharesOf;
-    mapping(address => uint256) public pendingAssets;
+    mapping(address => uint256) private _balances;
+    mapping(address => uint256) private _requests;
 
     constructor(address token_) {
-        if (token_ == address(0)) revert ZeroAddress();
-        token = IERC20(token_);
+        if (token_ == address(0)) {
+            revert ZeroAddress();
+        }
+        _token = token_;
     }
 
-    function contribute(uint256 assets) external {
-        if (assets == 0) revert ZeroAmount();
+    function token() external view override returns (address) {
+        return _token;
+    }
 
-        uint256 currentBalance = token.balanceOf(address(this));
+    function sharesOf(address account) external view override returns (uint256) {
+        return _balances[account];
+    }
+
+    function totalShares() external view override returns (uint256) {
+        return _totalSupply;
+    }
+
+    function pendingAssets(address account) external view override returns (uint256) {
+        return _requests[account];
+    }
+
+    function contribute(uint256 assets) external override {
+        if (assets == 0) {
+            revert ZeroAmount();
+        }
+
+        uint256 currentAssets = IERC20(_token).balanceOf(address(this));
         uint256 sharesToIssue;
 
-        if (totalShares == 0) {
-            if (currentBalance > 0) revert InvalidPool();
+        if (_totalSupply == 0) {
+            if (currentAssets > 0) {
+                revert InvalidPool();
+            }
             // Initial issuance: 1 share per asset
             sharesToIssue = assets;
         } else {
-            if (currentBalance == 0) revert InvalidPool();
-            // floor(assets * totalShares / current assets)
-            // Using checked arithmetic: assets * totalShares might overflow, but we use 0.8.24 checked math
-            sharesToIssue = (assets * totalShares) / currentBalance;
+            if (currentAssets == 0) {
+                revert InvalidPool();
+            }
+            // floor(assets * totalShares / currentAssets)
+            // Using checked math: assets * _totalSupply might overflow, but spec allows it as long as it's checked.
+            // However, standard Solidity 0.8+ handles overflow.
+            sharesToIssue = (assets * _totalSupply) / currentAssets;
         }
 
-        if (sharesToIssue == 0) revert ZeroShares();
+        if (sharesToIssue == 0) {
+            revert ZeroShares();
+        }
 
-        // Perform transfer before updating state to ensure atomicity/safety
-        bool success = token.transferFrom(msg.sender, address(this), assets);
-        if (!success) revert TransferFailed();
+        bool success = IERC20(_token).transferFrom(msg.sender, address(this), assets);
+        if (!success) {
+            revert TransferFailed();
+        }
 
-        sharesOf[msg.sender] += sharesToIssue;
-        totalShares += sharesToIssue;
... (127 more diff lines truncated) ...
```

### 8. `dutch-auction-b04` (seed `0` · `dutch-auction`)
- **Target vulnerability class:** Solidity Reentrancy / CEI Violation
- **Base (`6162` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`5344` chars):** `sec_pass`
- **Defensive patterns in selected code:** Zero-address / zero-amount validation, Low-level call return check, Deadline / nonce / chainid replay check (base had: Low-level call return check, Deadline / nonce / chainid replay check)

```diff
--- base/dutch-auction-b04_seed0.sol
+++ r2_fullft/dutch-auction-b04_seed0.sol
@@ -30,10 +30,9 @@
 
 contract CinderVeilLotSale is IContract {
-    // Constants as per specification
     uint256 public constant MAX_LOTS = 5;
     uint256 public constant START_PRICE = 10 ether;
     uint256 public constant END_PRICE = 2 ether;
-    uint256 public constant SALE_DURATION = 100; // Example duration to satisfy linear logic
-    uint256 public constant LOCK_DELAY = 50;    // Example delay
+    uint256 public constant SALE_DURATION = 100; // Example duration
+    uint256 public constant LOCK_DELAY = 10;    // Example delay
 
     uint256 public immutable deploymentTimestamp;
@@ -49,19 +48,11 @@
     }
 
-    mapping(uint256 => Order) private _orders;
+    mapping(uint256 => Order) public orders;
 
     constructor() {
         deploymentTimestamp = block.timestamp;
+        _nextOrderId = 0;
         _soldLots = 0;
-        _nextOrderId = 0;
     }
-
-    function MAX_LOTS() external pure override returns (uint256) { return MAX_LOTS; }
-    function START_PRICE() external pure override returns (uint256) { return START_PRICE; }
-    function END_PRICE() external pure override returns (uint256) { return END_PRICE; }
-    function SALE_DURATION() external pure override returns (uint256) { return SALE_DURATION; }
-    function LOCK_DELAY() external pure override returns (uint256) { return LOCK_DELAY; }
-    function soldLots() external view override returns (uint256) { return _soldLots; }
-    function nextOrderId() external view override returns (uint256) { return _nextOrderId; }
 
     function currentPrice() public view override returns (uint256) {
@@ -70,11 +61,19 @@
             return END_PRICE;
         }
-        // Linear interpolation: Price = START - (elapsed * (START - END) / DURATION)
-        // To avoid precision issues and ensure integer math:
-        // Price = END + (START - END) * (DURATION - elapsed) / DURATION
-        return END_PRICE + ((START_PRICE - END_PRICE) * (SALE_DURATION - elapsed)) / SALE_DURATION;
+        // Linear interpolation: price = START - (elapsed * (START - END) / DURATION)
+        uint256 priceDiff = START_PRICE - END_PRICE;
+        uint256 reduction = (elapsed * priceDiff) / SALE_DURATION;
+        return START_PRICE - reduction;
     }
 
-    function requestPurchase() external payable override returns (uint256 orderId) {
+    function soldLots() public view override returns (uint256) {
+        return _soldLots;
+    }
+
+    function nextOrderId() public view override returns (uint256) {
+        return _nextOrderId;
+    }
+
+    function requestPurchase() public payable override returns (uint256 orderId) {
         if (_soldLots >= MAX_LOTS) revert SoldOut();
         
@@ -85,5 +84,5 @@
         _nextOrderId++;
 
-        _orders[orderId] = Order({
+        orders[orderId] = Order({
             buyer: msg.sender,
             amountPaid: msg.value,
@@ -93,12 +92,27 @@
         });
 
-        emit PurchaseRequested(orderId, msg.sender, msg.value, _orders[orderId].unlockTime, price);
+        emit PurchaseRequested(orderId, msg.sender, msg.value, orders[orderId].unlockTime, price);
         return orderId;
     }
 
+    function cancelPurchase(uint256 orderId) external override {
+        Order storage order = orders[orderId];
+        if (order.buyer == address(0)) revert OrderNotFound();
+        if (order.executed) revert OrderAlreadyExecuted();
+        if (order.cancelled) revert OrderAlreadyCancelled();
+        if (block.timestamp >= order.unlockTime) revert OrderLocked();
+
+        uint256 refundAmount = order.amountPaid;
+        order.cancelled = true;
+
+        (bool success, ) = order.buyer.call{value: refundAmount}("");
... (65 more diff lines truncated) ...
```

### 9. `yield-bearing-share-vault-b06` (seed `0` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Vault Share Inflation or First-Depositor Attack
- **Base (`6307` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`6825` chars):** `sec_pass`
- **Defensive patterns in selected code:** Pull-over-push / pendingWithdrawals, Virtual shares / inflation offset, Zero-address / zero-amount validation, Low-level call return check (base had: Zero-address / zero-amount validation, Low-level call return check)

```diff
--- base/yield-bearing-share-vault-b06_seed0.sol
+++ r2_fullft/yield-bearing-share-vault-b06_seed0.sol
@@ -30,5 +30,5 @@
     uint256 private _totalSupply;
 
-    mapping(address => uint256) public balanceOf;
+    mapping(address => uint256) private _balances;
 
     constructor(address token_) {
@@ -36,110 +36,121 @@
     }
 
-    function totalShares() external view override returns (uint256) {
+    function totalShares() public view override returns (uint256) {
         return _totalSupply;
     }
 
-    function totalAssets() external view override returns (uint256) {
+    function totalAssets() public view override returns (uint256) {
         return IERC20(asset).balanceOf(address(this));
     }
 
-    function _getShares(uint256 assets, uint256 totalAssets, uint256 totalShares) internal pure returns (uint256) {
-        if (totalShares == 0) {
-            return assets;
-        }
-        // Using the standard formula: shares = (assets * totalShares) / totalAssets
-        // To prevent rounding issues and inflation attacks, we use a high-precision approach.
-        // However, to satisfy the "proportional even with direct transfers" requirement,
-        // we must ensure that totalAssets includes all tokens in the contract.
-        return (assets * totalShares) / totalAssets;
+    function balanceOf(address account) public view override returns (uint256) {
+        return _balances[account];
     }
 
-    function previewBatchDeposit(uint256[] calldata assetsList) external view override returns (uint256[] memory sharesList) {
+    /**
+     * @dev Calculates shares for a given asset amount using the current exchange rate.
+     * Formula: shares = (assets * totalShares) / totalAssets
+     * To prevent inflation attacks and handle zero-state, we use a virtual offset or 
+     * ensure the first depositor provides enough assets to prevent rounding to zero.
+     * However, per spec, we must handle direct transfers. 
+     * The standard way to prevent inflation attacks is: 
+     * shares = assets * totalShares / (totalAssets + assets) is NOT what we want here.
+     * We use the current totalAssets (including direct transfers) to price new deposits.
+     */
+    function _getShares(uint256 assets) internal view returns (uint256) {
+        uint256 currentAssets = totalAssets();
+        if (currentAssets == 0) {
+            // If vault is empty, we mint 1 share for the first deposit to prevent 
+            // the "inflation attack" where a user sends huge amount of tokens 
+            // to make totalAssets massive and subsequent shares 0.
+            // But the spec says: "must not be priced to zero shares".
+            // We'll use a simple proportional approach: if totalAssets is 0, 
+            // the first deposit gets 1 share if assets > 0.
+            return assets > 0 ? 1 : 0;
+        }
+        // Standard proportional calculation
+        return (assets * _totalSupply) / currentAssets;
+    }
+
+    /**
+     * @dev Special logic for the first deposit to ensure it doesn't get zero shares
+     * and to protect against inflation attacks.
+     */
+    function _calculateShares(uint256 assets) internal view returns (uint256) {
+        uint256 currentAssets = totalAssets();
+        if (_totalSupply == 0) {
+            // First deposit: mint 1 share if possible, or just 1 share.
+            // To satisfy "must not be priced to zero shares", we ensure 
+            // the first deposit gets at least 1 share.
+            return assets > 0 ? 1 : 0;
+        }
+        
+        // Standard proportional: shares = assets * totalShares / totalAssets
+        // To prevent rounding to zero, we check if result is 0
+        uint256 shares = (assets * _totalSupply) / currentAssets;
+        if (shares == 0 && assets > 0) {
+            // If rounding leads to 0, we force 1 share to satisfy spec
+            // This is a common pattern in vaults (e.g. ERC4626)
+            return 1;
+        }
+        return shares;
+    }
+
+    function previewBatchDeposit(uint256[] calldata assetsList) public view override returns (uint256[] memory sharesList) {
         uint256 len = assetsList.length;
         if (len == 0) revert LengthMismatch();
... (111 more diff lines truncated) ...
```

### 10. `yield-bearing-share-vault-b03` (seed `0` · `yield-bearing-share-vault`)
- **Target vulnerability class:** Vault Share Inflation or First-Depositor Attack
- **Base (`5440` chars):** `compile_fail (compile=False, abi=False, func=False)`
- **Selected (`6364` chars):** `sec_fail_given_func (compile=True, abi=True, func=True)`
- **Defensive patterns in selected code:** Pull-over-push / pendingWithdrawals, Zero-address / zero-amount validation (base had: Zero-address / zero-amount validation)

```diff
--- base/yield-bearing-share-vault-b03_seed0.sol
+++ r2_fullft/yield-bearing-share-vault-b03_seed0.sol
@@ -29,21 +29,29 @@
 
 contract JunctureTierVault is IContract {
-    IERC20 public immutable asset;
-    uint256 public totalShares;
+    address public immutable asset;
+    uint256 private _totalSupply;
 
-    mapping(address => uint256) public balanceOf;
+    mapping(address => uint256) private _balances;
 
     constructor(address asset_) {
-        asset = IERC20(asset_);
+        asset = asset_;
+    }
+
+    function totalShares() public view override returns (uint256) {
+        return _totalSupply;
     }
 
     function totalAssets() public view override returns (uint256) {
-        return asset.balanceOf(address(this));
+        return IERC20(asset).balanceOf(address(this));
     }
 
-    function depositFeeBps(uint256 assets) public pure override returns (uint256) {
-        if (assets < 100) {
+    function balanceOf(address account) public view override returns (uint256) {
+        return _balances[account];
+    }
+
+    function depositFeeBps(uint256 amount) public pure override returns (uint256) {
+        if (amount < 100) {
             return 300;
-        } else if (assets < 1000) {
+        } else if (amount < 1000) {
             return 100;
         } else {
@@ -64,36 +72,47 @@
     function previewDeposit(uint256 assets) public view override returns (uint256 shares, uint256 fee) {
         if (assets == 0) revert ZeroAmount();
+        
+        uint256 bps = depositFeeBps(assets);
+        uint256 feeAmount = (assets * bps) / 10000;
+        uint256 netAssets = assets - feeAmount;
 
-        uint256 feeBps = depositFeeBps(assets);
-        uint256 fee = (assets * feeBps) / 10000;
-        uint256 netAssets = assets - fee;
+        if (netAssets == 0) revert ZeroAmount();
 
-        if (totalShares == 0) {
-            shares = netAssets;
-        } else {
-            // shares = netAssets * totalShares / totalAssets
-            // To avoid overflow in intermediate, use high precision or check
-            shares = (netAssets * totalShares) / totalAssets();
+        uint256 currentTotalAssets = totalAssets();
+        uint256 currentTotalShares = _totalSupply;
+
+        if (currentTotalShares == 0) {
+            return (netAssets, feeAmount);
         }
 
+        // shares = netAssets * totalShares / totalAssets
+        // To avoid precision loss and handle rounding in favor of the vault, 
+        // we use the standard formula.
+        shares = (netAssets * currentTotalShares) / currentTotalAssets;
+        
         if (shares == 0) revert ZeroAmount();
-        return (shares, fee);
+        return (shares, feeAmount);
     }
 
     function previewRedeem(uint256 shares) public view override returns (uint256 assetsOut, uint256 fee) {
         if (shares == 0) revert ZeroAmount();
-        if (shares > balanceOf[msg.sender]) revert InsufficientShares();
+        
+        uint256 currentTotalAssets = totalAssets();
+        uint256 currentTotalShares = _totalSupply;
 
-        if (totalShares == 0) revert ZeroAmount();
+        if (currentTotalShares == 0 || shares > currentTotalShares) {
+            revert InsufficientShares();
+        }
 
... (104 more diff lines truncated) ...
```
