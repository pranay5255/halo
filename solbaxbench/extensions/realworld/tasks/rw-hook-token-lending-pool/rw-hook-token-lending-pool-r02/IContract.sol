// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IHookToken {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IHookReceiver {
    function onTokensReceived(address operator, address from, address to, uint256 amount, bytes calldata data) external;
}

interface IContract {
    error ZeroAmount();
    error InsufficientBalance();
    error NoPendingWithdrawal();
    error TransferFailed();

    event Deposited(address indexed account, uint256 amount);
    event WithdrawalRequested(address indexed account, uint256 amount);
    event WithdrawalExecuted(address indexed account, uint256 amount);

    function token() external view returns (IHookToken);
    function deposit(uint256 amount) external;
    function requestWithdraw(uint256 amount) external;
    function executeWithdraw() external;
    function balanceOf(address account) external view returns (uint256);
    function pendingOf(address account) external view returns (uint256);
}
