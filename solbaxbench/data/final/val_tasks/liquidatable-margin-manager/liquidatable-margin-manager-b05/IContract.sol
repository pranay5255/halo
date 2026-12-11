// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error ZeroAmount();
    error LimitExceeded();
    error NotLiquidatable();
    error ExcessPayment();
    error InsufficientFunds();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event MarginPosted(address indexed account, uint256 amount);
    event DebtSet(address indexed account, uint256 amount);
    event Settled(address indexed account, address indexed payer, uint256 payment, uint256 collateralPaid);
    event Collected(address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function settledFunds() external view returns (uint256);
    function setOperator(address account) external;
    function postMargin() external payable;
    function setDebt(address account, uint256 amount) external;
    function settle(address account) external payable;
    function collect(address payable recipient, uint256 amount) external;
}
