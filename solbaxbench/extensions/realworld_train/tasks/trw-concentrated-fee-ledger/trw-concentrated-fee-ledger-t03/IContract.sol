// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error OnlyCollector();
    error InvalidRange();
    error UnknownRange();
    error TickOutsideRange();
    error NoActiveRange();
    error NoActiveLiquidity();
    error InsufficientLiquidity();
    error IncorrectFee(uint256 expected, uint256 actual);
    error AccumulatorOverflow();
    error NothingToCollect();
    error TransferFailed();

    event RangeRegistered(uint256 indexed rangeId, uint64 lowerTick, uint64 upperTick);
    event RangeActivated(uint256 indexed rangeId, uint64 tick);
    event LiquidityIncreased(address indexed account, uint256 indexed rangeId, uint256 amount, uint256 settledFees);
    event LiquidityDecreased(address indexed account, uint256 indexed rangeId, uint256 amount, uint256 settledFees);
    event VolumeProcessed(
        address indexed payer,
        uint256 indexed rangeId,
        uint256 volume,
        uint256 feeAmount,
        uint256 growthDelta,
        uint256 dust
    );
    event FeesCollected(address indexed account, uint256 amount);
    event DustSwept(address indexed recipient, uint256 amount);

    function registerRange(uint64 lowerTick, uint64 upperTick) external returns (uint256 rangeId);
    function activateRange(uint256 rangeId, uint64 tick) external;
    function increaseLiquidity(uint256 rangeId, uint256 amount) external;
    function decreaseLiquidity(uint256 rangeId, uint256 amount) external;
    function processVolume(uint256 volume) external payable;
    function collectFees() external;
    function sweepDust() external;

    function previewFee(uint256 volume) external view returns (uint256);
    function currentFeeBps() external view returns (uint256);
    function pendingFees(uint256 rangeId, address account) external view returns (uint256);
    function claimableFees(address account) external view returns (uint256);
    function rangeInfo(uint256 rangeId)
        external
        view
        returns (uint64 lowerTick, uint64 upperTick, uint256 liquidity, uint256 feeGrowthInside);
    function positionInfo(uint256 rangeId, address account)
        external
        view
        returns (uint256 liquidity, uint256 feeGrowthInsideLast);
    function rangeCount() external view returns (uint256);
    function activeRangeId() external view returns (uint256);
    function tickCursor() external view returns (uint64);
    function feeCollector() external view returns (address);
    function globalFeeGrowth() external view returns (uint256);
    function totalVolume() external view returns (uint256);
    function totalFeesReceived() external view returns (uint256);
    function totalFeesPaid() external view returns (uint256);
    function protocolDust() external view returns (uint256);
}
