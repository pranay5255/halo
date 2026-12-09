// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error OnlyGrowthReporter();
    error AccountCapExceeded();
    error InsufficientLiquidity();
    error FeeGrowthOverflow();
    error NoFees();

    event FeeGrowthReported(uint256 delta, uint256 feeGrowthInside);
    event LiquidityIncreased(address indexed account, uint256 amount, uint256 newLiquidity, uint256 settledFees);
    event LiquidityDecreased(address indexed account, uint256 amount, uint256 newLiquidity, uint256 settledFees);
    event FeesCollected(address indexed account, uint256 amount);

    function reportFeeGrowth(uint256 delta) external;
    function increaseLiquidity(uint256 amount) external;
    function decreaseLiquidity(uint256 amount) external;
    function collectFees() external returns (uint256 amount);
    function pendingFees(address account) external view returns (uint256);
    function positionOf(address account) external view returns (uint256 liquidity, uint256 feeDebt, uint256 feeCredit);
    function feeGrowthInside() external view returns (uint256);
    function liquidityCap() external pure returns (uint256);
    function growthReporter() external view returns (address);
}
