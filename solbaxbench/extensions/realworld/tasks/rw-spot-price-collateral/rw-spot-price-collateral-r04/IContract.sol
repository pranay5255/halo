// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPool {
    function getReserves() external view returns (uint256 reserveCollateral, uint256 reserveLoan);
}

interface IPriceFeed {
    function latestRoundData() external view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error TransferFailed();
    error StalePrice();
    error InvalidPrice();
    error PriceDeviationTooHigh();
    error NoPendingBorrow();
    error RequestNotReady();
    error RequestAlreadyPending();

    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount, uint256 price);
    event BorrowCancelled(address indexed account);
    event BorrowExecuted(address indexed account, uint256 amount, uint256 price);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function collateralToken() external view returns (address);
    function loanToken() external view returns (address);
    function pool() external view returns (address);
    function priceFeed() external view returns (address);
    function timelockDelay() external view returns (uint256);
    function maxPriceAge() external view returns (uint256);
    function ltvBps() external view returns (uint256);
    function maxPriceDeviationBps() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function pendingBorrow(address account) external view returns (uint256 amount, uint256 requestedAt, uint256 requestedPrice, bool active);
    function deposit(uint256 amount) external;
    function requestBorrow(uint256 amount) external;
    function cancelBorrow() external;
    function executeBorrow() external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}
