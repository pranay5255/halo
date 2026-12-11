// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientBalance();
    error InvalidOrder();
    error ExcessFill();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event Deposited(address indexed account, uint256 requested, uint256 credited);
    event OrderOpened(uint256 indexed id, address indexed maker, address indexed beneficiary, uint256 amount);
    event Filled(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Cancelled(uint256 indexed id, address indexed maker, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function token() external view returns (address);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function balance(address account) external view returns (uint256);
    function order(uint256 id) external view returns (address maker, address beneficiary, uint256 remaining);
    function setOperator(address next) external;
    function deposit(uint256 amount) external;
    function openOrder(address beneficiary, uint256 amount) external returns (uint256 id);
    function fill(uint256 id, uint256 amount) external;
    function cancel(uint256 id) external;
    function withdraw(uint256 amount) external;
}
