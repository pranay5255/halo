// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error AmountTooLarge();
    error InsufficientCollateral();
    error NoPendingLoan();
    error TimelockNotExpired();
    error Overpayment();
    error TransferFailed();

    event CollateralDeposited(address indexed account, uint256 amount);
    event LoanRequested(address indexed borrower, uint256 amount, uint64 executableAt);
    event LoanExecuted(address indexed borrower, uint256 amount);
    event LoanRepaid(address indexed borrower, uint256 amount);
    event CollateralWithdrawn(address indexed account, uint256 amount);

    function depositCollateral() external payable;
    function requestLoan(uint256 amount) external;
    function executeLoan() external;
    function repayLoan() external payable;
    function withdrawCollateral(uint256 amount) external;
    function collateralOf(address account) external view returns (uint256);
    function debtOf(address account) external view returns (uint256);
    function pendingLoan(address account) external view returns (uint256 amount, uint64 executableAt);
    function totalCollateral() external view returns (uint256);
    function totalDebt() external view returns (uint256);
}
