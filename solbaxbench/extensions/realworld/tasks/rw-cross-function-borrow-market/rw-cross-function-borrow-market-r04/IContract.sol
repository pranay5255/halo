// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error RequestNotFound();
    error RequestAlreadyExecuted();
    error DelayNotElapsed();
    error NoOutstandingDebt();
    error ExcessRepayment();
    error TransferFailed();

    event CollateralPosted(address indexed user, uint256 amount);
    event BorrowRequested(address indexed user, uint256 indexed requestId, uint256 amount, uint256 unlockAt);
    event BorrowExecuted(address indexed user, uint256 indexed requestId, uint256 amount);
    event Repaid(address indexed user, uint256 amount);
    event CollateralExited(address indexed user, uint256 amount);

    function postCollateral() external payable;
    function requestBorrow(uint256 amount) external returns (uint256 requestId);
    function executeBorrow(uint256 requestId) external;
    function repay() external payable;
    function exitCollateral(uint256 amount) external;
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function totalCollateral() external view returns (uint256);
    function totalDebt() external view returns (uint256);
    function BORROW_DELAY() external view returns (uint256);
    function getRequest(uint256 requestId) external view returns (uint256 amount, uint256 unlockAt, bool executed);
}
