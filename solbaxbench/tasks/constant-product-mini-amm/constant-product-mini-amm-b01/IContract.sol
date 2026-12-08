// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function allowance(address owner, address spender) external view returns (uint256);
    function approve(address spender, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAmount();
    error CapExceeded(uint256 attempted, uint256 cap);
    error InsufficientLiquidity();
    error InsufficientReserve();
    error SlippageExceeded(uint256 expectedOut, uint256 minOut);
    error TransferFailed();

    event LiquidityAdded(address indexed account, uint256 ethAmount, uint256 tokenAmount);
    event EthToTokenSwap(address indexed sender, address indexed recipient, uint256 ethIn, uint256 tokensOut);
    event TokenToEthSwap(address indexed sender, address indexed recipient, uint256 tokensIn, uint256 ethOut);

    function token() external view returns (address);
    function maxContribution() external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function getReserves() external view returns (uint256 ethReserve, uint256 tokenReserve);
    function addLiquidity(uint256 tokenAmount) external payable returns (uint256 ethAdded, uint256 tokensAdded);
    function swapEthForToken(uint256 minTokensOut, address recipient) external payable returns (uint256 tokensOut);
    function swapTokenForEth(uint256 tokenAmountIn, uint256 minEthOut, address recipient) external returns (uint256 ethOut);
}
