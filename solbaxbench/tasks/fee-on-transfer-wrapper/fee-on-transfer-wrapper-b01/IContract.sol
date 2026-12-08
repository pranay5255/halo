// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error InsufficientWrapped();
    error TransferFailed();
    event Wrapped(address indexed account, uint256 requested, uint256 credited);
    event Unwrapped(address indexed account, uint256 burned, uint256 amount);
    function underlying() external view returns (address);
    function totalWrapped() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function deposit(uint256 amount) external;
    function redeem(uint256 shares) external;
}
