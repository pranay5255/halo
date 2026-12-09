// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function latestRoundData()
        external
        view
        returns (
            uint80 roundId,
            int256 answer,
            uint256 startedAt,
            uint256 updatedAt,
            uint80 answeredInRound
        );
}

interface IContract {
    error ZeroAmount();
    error CapExceeded();
    error InsufficientDeposit();
    error EmptyPool();
    error InvalidPrice();
    error StalePrice();
    error InsufficientCoverage();
    error DistributionTooSmall();
    error TransferFailed();
    error NoCollateralGain();

    event Deposited(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event LiquidationAbsorbed(
        address indexed liquidator,
        uint256 debtAmount,
        uint256 collateralAmount,
        uint256 price
    );
    event CollateralClaimed(address indexed account, uint256 amount);

    function stableToken() external view returns (address);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function accountCap() external view returns (uint256);
    function maxPriceAge() external view returns (uint256);
    function totalDeposits() external view returns (uint256);
    function depositOf(address account) external view returns (uint256);
    function pendingCollateral(address account) external view returns (uint256);

    function deposit(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function absorbLiquidation(uint256 debtAmount, uint256 collateralAmount) external;
    function claimCollateral() external;
}
