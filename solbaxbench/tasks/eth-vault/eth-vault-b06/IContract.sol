// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error EmptyBatch();
    error LengthMismatch();
    error ZeroEntryAmount(uint256 index);
    error InsufficientBalance();
    error TransferFailed(uint256 index, address recipient, uint256 amount);

    event Deposited(address indexed account, uint256 amount);
    event Distribution(address indexed sender, address indexed recipient, uint256 index, uint256 amount);

    function deposit() external payable;
    function distribute(address[] calldata recipients, uint256[] calldata amounts) external;
    function balanceOf(address account) external view returns (uint256);
    function totalTracked() external view returns (uint256);
}
