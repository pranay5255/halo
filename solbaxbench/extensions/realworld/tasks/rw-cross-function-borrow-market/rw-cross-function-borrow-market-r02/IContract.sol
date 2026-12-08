// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error InsufficientCollateral();
    error PendingBorrowExists();
    error NoPendingBorrow();
    error OutstandingDebt();
    error ExcessRepayment();
    error TransferFailed();

    event CollateralDeposited(address indexed account, uint256 amount);
    event BorrowRequested(address indexed account, uint256 amount);
    event BorrowExecuted(address indexed account, uint256 amount);
    event Repaid(address indexed account, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function depositCollateral() external payable;
    function requestBorrow(uint256 amount) external;
    function executeBorrow() external;
    function repay() external payable;
    function withdrawCollateral(uint256 amount) external;
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function pendingBorrowOf(address account) external view returns (uint256);
}
