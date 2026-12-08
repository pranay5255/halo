// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function getReserves() external view returns (uint256 reserveCollateral, uint256 reserveQuote);
    function latestPrice() external view returns (uint256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error NoPendingRequest();
    error PendingRequestExists();
    error RequestExpired();
    error PriceMoved();
    error InvalidReserves();
    error TransferFailed();
    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount, uint256 price, uint256 requestedAt);
    event BorrowExecuted(address indexed account, uint256 amount, uint256 price);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);
    event RequestCancelled(address indexed account);
    function collateralToken() external view returns (address);
    function pool() external view returns (address);
    function maxRequestAge() external view returns (uint256);
    function maxPriceDeviationBps() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function pendingAmount(address account) external view returns (uint256);
    function pendingPrice(address account) external view returns (uint256);
    function pendingAt(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function requestBorrow(uint256 amount) external;
    function executeBorrow() external;
    function cancelRequest() external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}
