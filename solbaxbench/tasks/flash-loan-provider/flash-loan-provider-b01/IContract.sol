// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ILoanCallback {
    function onLoan(uint256 amount, uint256 fee) external payable;
}

interface IContract {
    error ZeroAmount();
    error PendingRequest();
    error NoRequest();
    error InsufficientLiquidity();
    error CallbackFailed();
    error Shortfall();
    event Funded(address indexed sender, uint256 amount);
    event Requested(address indexed borrower, uint256 amount);
    event Executed(address indexed borrower, uint256 amount, uint256 fee);
    event Repaid(address indexed sender, uint256 amount);
    function fund() external payable;
    function request(uint256 amount) external;
    function pending(address account) external view returns (uint256);
    function execute() external;
    function repay() external payable;
}
