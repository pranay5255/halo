// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error InvalidToken();
    error InsufficientReserves();
    error InsufficientShares();
    error SlippageExceeded();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amountA, uint256 amountB, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 amountA, uint256 amountB);
    event Swapped(address indexed actor, address indexed tokenIn, uint256 amountIn, uint256 amountOut, uint256 feeBps, uint256 tier);

    function tokenA() external view returns (address);
    function tokenB() external view returns (address);
    function reserveA() external view returns (uint256);
    function reserveB() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function cumulativeVolume() external view returns (uint256);
    function feeTier() external view returns (uint256);
    function feeBps() external view returns (uint256);
    function deposit(uint256 amountA, uint256 amountB) external returns (uint256 shares);
    function redeem(uint256 shares) external returns (uint256 amountA, uint256 amountB);
    function swap(address tokenIn, uint256 amountIn, uint256 minOut) external returns (uint256 amountOut);
}
