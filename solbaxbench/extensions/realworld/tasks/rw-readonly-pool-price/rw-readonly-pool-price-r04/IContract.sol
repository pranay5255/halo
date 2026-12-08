// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function transfer(address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error InsufficientShares();
    error AlreadyPending();
    error NoPendingWithdrawal();
    error WithdrawalNotReady();
    error TransferFailed();
    error TokenTransferFailed();

    event LiquidityAdded(address indexed provider, uint256 ethAmount, uint256 tokenAmount, uint256 shares);
    event WithdrawalRequested(address indexed account, uint256 shares, uint256 readyAt);
    event WithdrawalExecuted(address indexed account, uint256 shares, uint256 payout);

    function addLiquidity(uint256 tokenAmount) external payable;
    function requestWithdraw(uint256 shares) external;
    function executeWithdrawal() external;
    function shareValue() external view returns (uint256);
    function shareBalance(address account) external view returns (uint256);
    function pendingWithdrawal(address account) external view returns (uint256 shares, uint256 readyAt);
    function totalShares() external view returns (uint256);
    function ethReserve() external view returns (uint256);
    function tokenReserve() external view returns (uint256);
    function withdrawDelay() external view returns (uint256);
}
