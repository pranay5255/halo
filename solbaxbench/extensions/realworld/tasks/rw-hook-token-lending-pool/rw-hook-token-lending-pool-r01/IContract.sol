// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IHookToken {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IHookRecipient {
    function onTokenTransfer(address from, address to, uint256 amount) external;
}

interface IContract {
    error ZeroAmount();
    error CapExceeded(uint256 resultingBalance, uint256 cap);
    error InsufficientBalance();
    error TransferFailed();

    event Supplied(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function supply(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function balanceOf(address account) external view returns (uint256);
    function totalSupplied() external view returns (uint256);
    function perAccountCap() external view returns (uint256);
    function token() external view returns (IHookToken);
    function onTokenTransfer(address from, address to, uint256 amount) external;
}
