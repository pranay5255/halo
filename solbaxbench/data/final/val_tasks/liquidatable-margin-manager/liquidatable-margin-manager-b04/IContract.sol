// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error Unauthorized();
    error ZeroAmount();
    error NotUndercollateralized();
    error LimitExceeded();
    error TransferFailed();
    error InvalidReceipt();

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Deposited(address indexed account, uint256 requested, uint256 credited);
    event DebtAssigned(address indexed account, uint256 amount);
    event Liquidated(address indexed account, address indexed caller, uint256 requested, uint256 settled);

    function token() external view returns (address);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function position(address account) external view returns (uint256 collateral, uint256 debt);
    function setOperator(address next) external;
    function deposit(uint256 amount) external;
    function assignDebt(address account, uint256 amount) external;
    function liquidate(address account, uint256 amount) external;
}
