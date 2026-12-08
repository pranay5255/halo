// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientShares();
    error InsufficientReserves();
    error InvalidToken();
    error SlippageExceeded();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amountX, uint256 amountY, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 amountX, uint256 amountY);
    event Swapped(address indexed account, address indexed tokenIn, uint256 amountIn, uint256 amountOut);

    function tokenX() external view returns (address);
    function tokenY() external view returns (address);
    function reserveX() external view returns (uint256);
    function reserveY() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function deposit(uint256 amountX, uint256 amountY) external returns (uint256 shares);
    function redeem(uint256 shares) external returns (uint256 amountX, uint256 amountY);
    function swap(address tokenIn, uint256 amountIn, uint256 minOut) external returns (uint256 amountOut);
}
