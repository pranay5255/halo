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
    error BreakerOpen();
    error PendingAbsorbExists();
    error NoPendingAbsorb();
    error InsufficientShares();
    error NoGainAvailable();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amount, uint256 shares);
    event Withdrawn(address indexed account, uint256 amount, uint256 shares);
    event AbsorbRequested(uint256 collateralAmount, uint256 shareSnapshot);
    event AbsorbExecuted(uint256 collateralAmount, uint256 gainPerShare);
    event GainClaimed(address indexed account, uint256 amount);
    event BreakerTripped(uint256 atTimestamp);

    function stableToken() external view returns (address);
    function collateralToken() external view returns (address);
    function priceFeed() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function poolBalance() external view returns (uint256);
    function gainPerShare() external view returns (uint256);
    function breaker() external view returns (bool);
    function pendingCollateral() external view returns (uint256);
    function pendingShares() external view returns (uint256);
    function sharesOf(address account) external view returns (uint256);
    function claimedOf(address account) external view returns (uint256);
    function claimableGain(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function withdraw(uint256 shares) external;
    function requestAbsorb(uint256 collateralAmount) external;
    function executeAbsorb() external;
    function claimGain() external;
}
