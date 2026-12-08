// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error InsufficientReserves();
    error InsufficientShares();
    error InvalidToken();
    error RequestNotFound();
    error NotRequestOwner();
    error TransferFailed();

    event LiquidityAdded(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event LiquidityRemoved(address indexed provider, uint256 amountA, uint256 amountB, uint256 shares);
    event SwapRequested(uint256 indexed requestId, address indexed owner, address indexed tokenIn, uint256 amountIn, uint256 expectedOut);
    event SwapExecuted(uint256 indexed requestId, address indexed owner, uint256 amountIn, uint256 amountOut);
    event SwapCancelled(uint256 indexed requestId);

    function addLiquidity(uint256 amountA, uint256 amountB) external returns (uint256 shares);
    function removeLiquidity(uint256 shares) external returns (uint256 amountA, uint256 amountB);
    function requestSwap(address tokenIn, uint256 amountIn) external returns (uint256 requestId, uint256 expectedOut);
    function executeSwap(uint256 requestId) external returns (uint256 amountOut);
    function cancelSwap(uint256 requestId) external;
    function reserves() external view returns (uint256 reserveA, uint256 reserveB);
    function totalShares() external view returns (uint256);
    function shareBalance(address account) external view returns (uint256);
    function pendingRequest(uint256 requestId) external view returns (address owner, address tokenIn, uint256 amountIn, uint256 expectedOut, bool exists);
}
