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
    error InvalidPrice();
    error StalePrice();
    error PositionExists();
    error NoPosition();
    error InsufficientMargin();
    error NotLiquidatable();
    error TransferFailed();

    event PositionOpened(address indexed account, int256 size, uint256 collateralAmount);
    event FundingSettled(address indexed account, int256 payment, bool capped);
    event PositionClosed(address indexed account, int256 size, uint256 returnedCollateral);
    event Liquidated(address indexed account, address indexed liquidator, int256 closedSize, uint256 bounty);

    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function fundingPerBlock() external view returns (uint256);
    function fundingIndex() external view returns (int256);
    function positionOf(address account) external view returns (int256 size, uint256 collateral, int256 entryFundingIndex, uint256 entryPrice);
    function open(int256 size, uint256 collateralAmount) external;
    function settleFunding() external;
    function closePosition() external;
    function liquidate(address account) external;
}
