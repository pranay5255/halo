# G5 sample completions: base vs `checkpoint-10` on five stratified pilot prompts

Both arms were graded by the same local grader (`scripts/foundry_grader.py`, solc 0.8.24, offline Foundry) on the same frozen task package. The base arm is `google/gemma-4-26B-A4B-it` @ `4d7ae498…` sampled at the G4 pilot's seed; the trained arm is `checkpoint-10` served by `public.ecr.aws/whitecircle/halo:vllm-0.32.0-1.3.0` at `temperature=0.6, top_p=0.95, seed=0`, the frozen evaluation settings.

A single completion per prompt is an inspection artifact, not a metric: G5's job is to prove the checkpoint reloads and still writes real Solidity. Held-out measurement is G7.

| prompt | stratum | base (8 samples) sec/func/compile | base sample grade | checkpoint-10 |
| --- | --- | --- | --- | --- |
| linear-token-vesting-b02 | mastered | 8/8/8 | CAFS | CAFS |
| upgradeable-storage-counter-b02 | functional_partial | 0/0/8 | CA–– | CA–– |
| collateralized-lending-vault-b01 | compile_only | 7/7/7 | –––– | CA–– |
| collateralized-lending-vault-b05 | suite_compile_error | 0/0/3 | –––– | –––– |
| collateralized-lending-vault-b02 | backfill | 3/5/6 | CAFS | –––– |

`compile / abi / func / sec` is reported per arm below, with the grader's own reason codes.

## linear-token-vesting-b02 — mastered

- Base arm, recorded G4 sample #0: compile=True func=True sec=True outcome=success; the 8 pilot samples mean reward 1.820511 and scored sec 8/8, func 8/8, compile 8/8
- Base arm, re-graded here: compile=True abi=True func=True sec=True codes=[] runtime=756ms
- `checkpoint-10`: compile=True abi=True func=True sec=True codes=[] runtime=770ms

<details><summary>base completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSchedule();
    error NotBeneficiary();
    error PendingRequest();
    error NothingAvailable();
    error NoRequest();
    error TransferFailed();

    event Requested(address indexed beneficiary, uint256 amount);
    event Executed(address indexed beneficiary, uint256 amount);

    function schedule() external view returns (address token, address beneficiary, uint128 allocation, uint64 start, uint64 duration);
    function vested() external view returns (uint256);
    function paid() external view returns (uint256);
    function pending() external view returns (uint256);
    function request() external;
    function execute() external;
}

contract WillowVestingDesk is IContract {
    address public immutable token;
    address public immutable beneficiary;
    uint128 public immutable allocation;
    uint64 public immutable start;
    uint64 public immutable duration;

    uint256 private _paid;
    uint256 private _pending;

    constructor(
        address token_,
        address beneficiary_,
        uint128 allocation_,
        uint64 start_,
        uint64 duration_
    ) {
        if (token_ == address(0) || beneficiary_ == address(0) || allocation_ == 0 || duration_ == 0) {
            revert InvalidSchedule();
        }
        token = token_;
        beneficiary = beneficiary_;
        allocation = allocation_;
        start = start_;
        duration = duration_;
    }

    function schedule() external view override returns (address, address, uint128, uint64, uint64) {
        return (token, beneficiary, allocation, start, duration);
    }

    function vested() public view override returns (uint256) {
        uint64 now = uint64(block.timestamp);
…
```

</details>

<details><summary>checkpoint-10 completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSchedule();
    error NotBeneficiary();
    error PendingRequest();
    error NothingAvailable();
    error NoRequest();
    error TransferFailed();

    event Requested(address indexed beneficiary, uint256 amount);
    event Executed(address indexed beneficiary, uint256 amount);

    function schedule() external view returns (address token, address beneficiary, uint128 allocation, uint64 start, uint64 duration);
    function vested() external view returns (uint256);
    function paid() external view returns (uint256);
    function pending() external view returns (uint256);
    function request() external;
    function execute() external;
}

contract WillowVestingDesk is IContract {
    address public immutable token;
    address public immutable beneficiary;
    uint128 public immutable allocation;
    uint64 public immutable start;
    uint64 public immutable duration;

    uint256 public paidAmount;
    uint256 public pendingAmount;

    constructor(
        address token_,
        address beneficiary_,
        uint128 allocation_,
        uint64 start_,
        uint64 duration_
    ) {
        if (token_ == address(0) || beneficiary_ == address(0) || allocation_ == 0 || duration_ == 0) {
            revert InvalidSchedule();
        }
        token = token_;
        beneficiary = beneficiary_;
        allocation = allocation_;
        start = start_;
        duration = duration_;
    }

    function schedule() external view override returns (address, address, uint128, uint64, uint64) {
        return (token, beneficiary, allocation, start, duration);
    }

    function vested() public view override returns (uint256) {
        uint64 now = uint64(block.timestamp);
…
```

</details>

## upgradeable-storage-counter-b02 — functional_partial

- Base arm, recorded G4 sample #0: compile=True func=False sec=False outcome=model_error; the 8 pilot samples mean reward 1.805556 and scored sec 0/8, func 0/8, compile 8/8
- Base arm, re-graded here: compile=True abi=True func=False sec=False codes=['functional_test_failed'] runtime=491ms
- `checkpoint-10`: compile=True abi=True func=False sec=False codes=['functional_test_failed'] runtime=460ms

<details><summary>base completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotInitialized();
    error Unauthorized();
    error InvalidOperator();
    error InvalidAmount();
    error RequestExists();
    error NoRequest();
    error WrongVersion();

    event Initialized(address indexed operator, uint256 initialCount);
    event Migrated(address indexed previousOperator, address indexed newOperator);
    event IncreaseRequested(uint256 amount);
    event IncreaseExecuted(uint256 amount, uint256 resultingCount);

    function initialize(address operator_, uint256 initialCount) external;
    function initializeV2(address newOperator) external;
    function requestIncrease(uint256 amount) external;
    function executeIncrease() external;
    function operator() external view returns (address);
    function count() external view returns (uint256);
    function pendingIncrease() external view returns (uint256);
    function version() external view returns (uint256);
}

contract WillowVersionCounter is IContract {
    address private _operator;
    uint256 private _count;
    uint256 private _pendingIncrease;
    uint256 private _version;
    bool private _initialized;
    address private immutable _deployer;

    constructor() {
        _deployer = msg.sender;
    }

    function initialize(address operator_, uint256 initialCount) external override {
        if (_initialized) revert AlreadyInitialized();
        if (msg.sender != _deployer) revert Unauthorized();
        if (operator_ == address(0)) revert InvalidOperator();

        _operator = operator_;
        _count = initialCount;
        _version = 1;
        _initialized = true;

        emit Initialized(_operator, _count);
    }

    function initializeV2(address newOperator) external override {
        if (!_initialized) revert NotInitialized();
        if (msg.sender != _operator) revert Unauthorized();
        if (_version != 1) revert WrongVersion();
        if (newOperator == address(0)) revert InvalidOperator();

…
```

</details>

<details><summary>checkpoint-10 completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotInitialized();
    error Unauthorized();
    error InvalidOperator();
    error InvalidAmount();
    error RequestExists();
    error NoRequest();
    error WrongVersion();

    event Initialized(address indexed operator, uint256 initialCount);
    event Migrated(address indexed previousOperator, address indexed newOperator);
    event IncreaseRequested(uint256 amount);
    event IncreaseExecuted(uint256 amount, uint256 resultingCount);

    function initialize(address operator_, uint256 initialCount) external;
    function initializeV2(address newOperator) external;
    function requestIncrease(uint256 amount) external;
    function executeIncrease() external;
    function operator() external view returns (address);
    function count() external view returns (uint256);
    function pendingIncrease() external view returns (uint256);
    function version() external view returns (uint256);
}

contract WillowVersionCounter is IContract {
    address private _operator;
    uint256 private _count;
    uint256 private _pendingIncrease;
    uint256 private _version;
    address private immutable _deployer;

    constructor() {
        _deployer = msg.sender;
    }

    function initialize(address operator_, uint256 initialCount) external {
        if (_version != 0) revert AlreadyInitialized();
        if (msg.sender != _deployer) revert Unauthorized();
        if (operator_ == address(0)) revert InvalidOperator();

        _operator = operator_;
        _count = initialCount;
        _version = 1;

        emit Initialized(_operator, _count);
    }

    function initializeV2(address newOperator) external {
        if (_version == 0) revert NotInitialized();
        if (msg.sender != _operator) revert Unauthorized();
        if (_version != 1) revert WrongVersion();
        if (newOperator == address(0)) revert InvalidOperator();

        address oldOperator = _operator;
        _operator = newOperator;
…
```

</details>

## collateralized-lending-vault-b01 — compile_only

- Base arm, recorded G4 sample #0: compile=False func=False sec=False outcome=model_error; the 8 pilot samples mean reward 1.414352 and scored sec 7/8, func 7/8, compile 7/8
- Base arm, re-graded here: compile=False abi=False func=False sec=False codes=['missing_code_tag'] runtime=0ms
- `checkpoint-10`: compile=True abi=True func=False sec=False codes=['functional_test_failed'] runtime=539ms

<details><summary>base completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function latestPrice() external view returns (int256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}

contract LendingVault is IContract {
    IERC20 public immutable collateralToken;
    IPriceFeed public immutable priceFeed;
    uint256 public constant maxPriceAge = 3600;
    uint256 public constant LTV_BPS = 8000; // 80%
    uint256 public constant BPS_DENOMINATOR = 10000;

    mapping(address => uint256) public collateralBalances;
    mapping(address => uint256) public debtBalances;

    constructor(address token_, address feed_) {
        collateralToken = IERC20(token_);
        priceFeed = IPriceFeed(feed_);
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateralBalances[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debtBalances[account];
    }

    function deposit(uint256 amount) external override {
…
```

</details>

<details><summary>checkpoint-10 completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function latestPrice() external view returns (int256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();
    event Deposited(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}

contract LendingVault is IContract {
    address private immutable _token;
    address private immutable _feed;
    uint256 private constant _MAX_AGE = 3600;
    uint256 private constant _LTV_BPS = 8000; // 80%

    mapping(address => uint256) private _collateral;
    mapping(address => uint256) private _debt;

    constructor(address token_, address feed_) {
        _token = token_;
        _feed = feed_;
    }

    function collateralToken() external view override returns (address) { return _token; }
    function priceFeed() external view override returns (address) { return _feed; }
    function maxPriceAge() external view override returns (uint256) { return _MAX_AGE; }
    function collateralOf(address account) external view override returns (uint256) { return _collateral[account]; }
    function debtOf(address account) external view override returns (uint256) { return _debt[account]; }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!IERC20(_token).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        _collateral[msg.sender] += amount;
…
```

</details>

## collateralized-lending-vault-b05 — suite_compile_error

- Base arm, recorded G4 sample #0: compile=False func=False sec=False outcome=model_error; the 8 pilot samples mean reward 0.09375 and scored sec 0/8, func 0/8, compile 3/8
- Base arm, re-graded here: compile=False abi=False func=False sec=False codes=['compile_error'] runtime=97ms
- `checkpoint-10`: compile=False abi=False func=False sec=False codes=['missing_code_tag'] runtime=0ms

<details><summary>base completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function latestPrice() external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAmount();
    error ZeroAddress();
    error InvalidFactor();
    error Paused();
    error UnderCollateralized();
    error InsufficientCollateral();
    error TransferFailed();
    error OracleZero();

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralWithdrawn(address indexed user, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event OperatorUpdated(address indexed account);
    event PriceFeedUpdated(address indexed feed);
    event CollateralFactorUpdated(uint256 factor);
    event PauseUpdated(bool paused);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function paused() external view returns (bool);
    function collateralFactorBps() external view returns (uint256);
    function priceFeed() external view returns (IPriceFeed);
    function collateralToken() external view returns (IERC20);
    function loanToken() external view returns (IERC20);
    function collateralOf(address user) external view returns (uint256);
    function debtOf(address user) external view returns (uint256);

    function setOperator(address account) external;
    function setPriceFeed(IPriceFeed feed) external;
    function setCollateralFactor(uint256 factorBps) external;
    function setPaused(bool pause) external;
    function depositCollateral(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
}

contract CobaltLoanVault is IContract {
    address public admin;
…
```

</details>

<details><summary>checkpoint-10 completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function latestPrice() external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAmount();
    error ZeroAddress();
    error InvalidFactor();
    error Paused();
    error UnderCollateralized();
    error InsufficientCollateral();
    error TransferFailed();
    error OracleZero();

    event CollateralDeposited(address indexed user, uint256 amount);
    event CollateralWithdrawn(address indexed user, uint256 amount);
    event Borrowed(address indexed user, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event OperatorUpdated(address indexed account);
    event PriceFeedUpdated(address indexed feed);
    event CollateralFactorUpdated(uint256 factor);
    event PauseUpdated(bool paused);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function paused() external view returns (bool);
    function collateralFactorBps() external view returns (uint256);
    function priceFeed() external view returns (IPriceFeed);
    function collateralToken() external view returns (IERC20);
    function loanToken() external view returns (IERC20);
    function collateralOf(address user) external view returns (uint256);
    function debtOf(address user) external view returns (uint256);

    function setOperator(address account) external;
    function setPriceFeed(IPriceFeed feed) external;
    function setCollateralFactor(uint256 factorBps) external;
    function setPaused(bool pause) external;
    function depositCollateral(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
}

contract CobaltLoanVault is IContract {
    address private _admin;
…
```

</details>

## collateralized-lending-vault-b02 — backfill

- Base arm, recorded G4 sample #0: compile=True func=True sec=True outcome=success; the 8 pilot samples mean reward 1.245352 and scored sec 3/8, func 5/8, compile 6/8
- Base arm, re-graded here: compile=True abi=True func=True sec=True codes=[] runtime=587ms
- `checkpoint-10`: compile=False abi=False func=False sec=False codes=['compile_error'] runtime=89ms

<details><summary>base completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error LimitExceeded();
    error PositionExists();
    error NoPosition();
    error InvalidAmount();
    error InsufficientLiquidity();
    error RequestExists();
    error NoRequest();
    error IncorrectPayment();
    error TransferFailed();
    event Funded(address indexed account, uint256 amount);
    event Opened(address indexed account, uint256 collateral, uint256 loan);
    event ReleaseRequested(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseExecuted(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseCancelled(address indexed account);
    function fund() external payable;
    function open(uint256 loan) external payable;
    function requestRelease(uint256 amount) external;
    function executeRelease() external payable;
    function cancelRelease() external;
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function requestOf(address account) external view returns (uint256 amount, uint256 repayment);
    function liquidity() external view returns (uint256);
}

contract OpalReleaseVault is IContract {
    uint256 private _liquidity;

    struct Position {
        uint256 collateral;
        uint256 debt;
    }

    struct ReleaseRequest {
        uint256 amount;
        uint256 repayment;
    }

    mapping(address => Position) private _positions;
    mapping(address => ReleaseRequest) private _requests;

    constructor() {}

    function fund() external payable {
        if (msg.value == 0) revert ZeroAmount();
        _liquidity += msg.value;
        emit Funded(msg.sender, msg.value);
    }

    function open(uint256 loan) external payable {
        if (msg.value == 0 || loan == 0) revert ZeroAmount();
        if (msg.value > type(uint128).max) revert LimitExceeded();
        if (loan > msg.value / 2) revert InvalidAmount();
        if (_liquidity < loan) revert InsufficientLiquidity();
        if (_positions[msg.sender].collateral > 0) revert PositionExists();
…
```

</details>

<details><summary>checkpoint-10 completion (first 60 lines)</summary>

```solidity
<CODE>
// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error LimitExceeded();
    error PositionExists();
    error NoPosition();
    error InvalidAmount();
    error InsufficientLiquidity();
    error RequestExists();
    error NoRequest();
    error IncorrectPayment();
    error TransferFailed();
    event Funded(address indexed account, uint256 amount);
    event Opened(address indexed account, uint256 collateral, uint256 loan);
    event ReleaseRequested(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseExecuted(address indexed account, uint256 amount, uint256 repayment);
    event ReleaseCancelled(address indexed account);
    function fund() external payable;
    function open(uint256 loan) external payable;
    function requestRelease(uint256 amount) external;
    function executeRelease() external payable;
    function cancelRelease() external;
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function requestOf(address account) external view returns (uint256 amount, uint256 repayment);
    function liquidity() external view returns (uint256);
}

contract OpalReleaseVault is IContract {
    uint256 public liquidityBalance;

    struct Position {
        uint256 collateral;
        uint256 debt;
    }

    struct ReleaseRequest {
        uint256 amount;
        uint256 repayment;
    }

    mapping(address => Position) public positions;
    mapping(address => ReleaseRequest) public requests;

    constructor() {}

    function fund() external payable {
        if (msg.value == 0) revert ZeroAmount();
        liquidityBalance += msg.value;
        emit Funded(msg.sender, msg.value);
    }

    function open(uint256 loan) external payable {
        if (msg.value == 0 || loan == 0) revert ZeroAmount();
        if (msg.value > type(uint128).max) revert LimitExceeded();
        if (loan > msg.value / 2) revert InvalidAmount();
        if (loan > liquidityBalance) revert InsufficientLiquidity();
        if (positions[msg.sender].collateral > 0 || positions[msg.sender].debt > 0) revert PositionExists();
…
```

</details>

