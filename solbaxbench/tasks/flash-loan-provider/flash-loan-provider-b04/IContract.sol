// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IFlashCallback {
    function onFlashLoan(uint256 amount, uint256 fee) external payable;
}

interface IContract {
    error Unauthorized();
    error ZeroAmount();
    error InsufficientLiquidity();
    error LoanActive();
    error CallbackFailed();
    error Underpaid();

    event OperatorSet(address indexed operator);
    event FeeSet(uint256 amount);
    event Funded(address indexed sender, uint256 amount);
    event LoanCompleted(address indexed operator, uint256 amount, uint256 fee);

    receive() external payable;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function fee() external view returns (uint256);
    function setOperator(address account) external;
    function setFee(uint256 amount) external;
    function fund() external payable;
    function loan(uint256 amount) external;
}
