// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error UnknownToken();
    error CapExceeded();
    error InsufficientBalance();
    error TransferFailed();

    event Deposited(address indexed account, address indexed token, uint256 requested, uint256 credited);
    event Swapped(address indexed account, address indexed tokenIn, address indexed tokenOut, uint256 amount);
    event Withdrawn(address indexed account, address indexed token, uint256 amount);

    function tokenA() external view returns (address);
    function tokenB() external view returns (address);
    function capPerAccount() external view returns (uint256);
    function balanceOf(address account, address token) external view returns (uint256);
    function contributed(address account) external view returns (uint256);
    function deposit(address token, uint256 amount) external;
    function swap(address tokenIn, uint256 amount) external;
    function withdraw(address token, uint256 amount) external;
}
