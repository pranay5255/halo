// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error LengthMismatch();
    error ZeroAddress();
    error IdenticalTokens();
    error PoolNotReady();
    error SharesTooLow();
    error InsufficientShares();
    error AmountOutTooLow();
    error TransferFailed();

    event LiquidityAdded(address indexed provider, uint256 amount0, uint256 amount1, uint256 sharesMinted);
    event LiquidityRemoved(address indexed provider, uint256 sharesBurned, uint256 amount0, uint256 amount1);
    event SwapEntry(address indexed sender, address indexed recipient, bool zeroForOne, uint256 amountIn, uint256 amountOut);
    event BatchSwap0For1(address indexed sender, uint256 totalIn, uint256 totalOut, uint256 entries);
    event BatchSwap1For0(address indexed sender, uint256 totalIn, uint256 totalOut, uint256 entries);

    function token0() external view returns (address);
    function token1() external view returns (address);
    function totalShares() external view returns (uint256);
    function shareBalanceOf(address account) external view returns (uint256);
    function getReserves() external view returns (uint256 reserve0, uint256 reserve1);

    function addLiquidity(uint256 amount0Desired, uint256 amount1Desired, uint256 minSharesOut)
        external
        returns (uint256 amount0Used, uint256 amount1Used, uint256 sharesOut);

    function removeLiquidity(uint256 sharesIn, uint256 minAmount0, uint256 minAmount1)
        external
        returns (uint256 amount0Out, uint256 amount1Out);

    function batchSwapToken0ForToken1(uint256[] calldata amountsIn, address[] calldata recipients, uint256 minTotalOut)
        external
        returns (uint256 totalOut);

    function batchSwapToken1ForToken0(uint256[] calldata amountsIn, address[] calldata recipients, uint256 minTotalOut)
        external
        returns (uint256 totalOut);
}
