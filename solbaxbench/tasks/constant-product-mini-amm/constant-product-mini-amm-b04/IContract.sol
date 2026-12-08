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
    error InsufficientReserves();
    error InsufficientShares();
    error SlippageExceeded();
    error NotReady();
    error UnknownRequest();
    error TransferFailed();

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 shares, uint256 amountA, uint256 amountB);
    event SwapRequested(uint256 indexed requestId, address indexed trader, bool aToB, uint256 amountIn, uint256 readyAt);
    event SwapExecuted(uint256 indexed requestId, address indexed trader, bool aToB, uint256 amountIn, uint256 amountOut);

    function tokenA() external view returns (address);
    function tokenB() external view returns (address);
    function delay() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function reserveA() external view returns (uint256);
    function reserveB() external view returns (uint256);
    function pendingSwap(uint256 requestId) external view returns (address trader, bool aToB, uint256 amountIn, uint256 minOut, uint256 readyAt);
    function addLiquidity(uint256 amountA, uint256 amountB) external returns (uint256 shares);
    function removeLiquidity(uint256 shares) external;
    function requestSwap(bool aToB, uint256 amountIn, uint256 minOut) external returns (uint256 requestId);
    function executeSwap(uint256 requestId) external;
}
