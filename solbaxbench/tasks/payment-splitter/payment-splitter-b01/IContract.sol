// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidRecipients();
    error InvalidIndex();
    error ZeroAmount();
    error AlreadyPending();
    error NoCredit();
    error NoPending();
    error TransferFailed();

    event Funded(address indexed sender, uint256 amount);
    event Requested(address indexed recipient, uint256 amount);
    event Executed(address indexed recipient, uint256 amount);

    function fund() external payable;
    function request() external;
    function execute(address recipient_) external;
    function recipient(uint256 index) external view returns (address);
    function creditOf(address account) external view returns (uint256);
    function pendingOf(address account) external view returns (uint256);
}
