// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
    function allowance(address owner, address spender) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error TransferFailed();
    error InsufficientCollateral();
    error DebtTooHigh();
    error RepayExceedsDebt();
    error PositionHealthy();
    error Unauthorized();
    error VolumeOverflow();

    event CollateralDeposited(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    event Borrowed(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event Liquidated(address indexed liquidator, address indexed account, uint256 repaidDebt, uint256 seizedCollateral, uint256 bonusBps, uint256 newCumulativeVolume);
    event PriceUpdated(uint256 newPriceBps);

    function depositCollateral(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
    function borrow(uint256 amount) external;
    function repay(uint256 amount) external;
    function liquidate(address account, uint256 repayAmount) external;
    function setCollateralPriceBps(uint256 newPriceBps) external;

    function positionOf(address account) external view returns (uint256 collateral, uint256 debt);
    function cumulativeLiquidated(address account) external view returns (uint256);
    function quoteLiquidationBonusBps(address liquidator) external view returns (uint256);
    function collateralToken() external view returns (address);
    function owner() external view returns (address);
    function collateralPriceBps() external view returns (uint256);
}
