// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IFlashDeskBorrower {
    function onFlashLoan(address operator, uint256 amount, uint256 fee, bytes calldata data) external payable;
}

interface IContract {
    error InvalidAddress();
    error InvalidFee();
    error Unauthorized();
    error ZeroAmount();
    error InsufficientLiquidity();
    error TransferFailed();
    error CallbackFailed();
    error NotRepaid();
    error NotLoan();
    error Locked();

    event OperatorChanged(address indexed oldOperator, address indexed newOperator);
    event Funded(address indexed admin, uint256 amount);
    event Withdrawn(address indexed recipient, uint256 amount);
    event LoanCompleted(address indexed borrower, uint256 amount, uint256 fee);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function feeBps() external view returns (uint256);
    function setOperator(address newOperator) external;
    function fund() external payable;
    function withdraw(address payable recipient, uint256 amount) external;
    function lend(address borrower, uint256 amount, bytes calldata data) external;
    receive() external payable;
}
