// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPoolPriceFeed {
    function getReserves() external view returns (uint256 reserveCollateral, uint256 reserveLoan);
    function latestPrice() external view returns (uint256 price, uint256 updatedAt);
}

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error ExcessiveRepayment();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();
    error NoSuchRequest();
    error NotRequestOwner();
    error RequestAlreadyExecuted();
    error PoolSkewed();

    event Deposited(address indexed account, uint256 amount);
    event BorrowRequested(uint256 indexed requestId, address indexed borrower, uint256 amount, uint256 price);
    event BorrowExecuted(uint256 indexed requestId, address indexed borrower, uint256 amount);
    event RequestCancelled(uint256 indexed requestId);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function collateralToken() external view returns (address);
    function loanToken() external view returns (address);
    function pool() external view returns (address);
    function maxPriceAge() external view returns (uint256);
    function maxReserveDeviationBps() external view returns (uint256);
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function requestCount() external view returns (uint256);
    function requestBorrower(uint256 requestId) external view returns (address);
    function requestAmount(uint256 requestId) external view returns (uint256);
    function requestPrice(uint256 requestId) external view returns (uint256);
    function requestExecuted(uint256 requestId) external view returns (bool);
    function deposit(uint256 amount) external;
    function requestBorrow(uint256 amount) external returns (uint256 requestId);
    function executeBorrow(uint256 requestId) external;
    function cancelRequest(uint256 requestId) external;
    function repay(uint256 amount) external;
    function withdrawCollateral(uint256 amount) external;
}
