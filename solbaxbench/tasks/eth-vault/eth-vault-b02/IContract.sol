// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error PendingExit();
    error InvalidRecipient();
    error InsufficientCredit();
    error NotOwner();
    error NoPendingExit();
    error TransferFailed();

    event Deposited(address indexed owner, uint256 amount);
    event ExitRequested(address indexed owner, address indexed recipient, uint256 amount);
    event ExitExecuted(address indexed owner, address indexed recipient, uint256 amount);
    event ExitCancelled(address indexed owner, uint256 amount);

    function deposit() external payable;
    function creditOf(address account) external view returns (uint256);
    function pendingOf(address account) external view returns (address recipient, uint256 amount);
    function requestExit(address payable recipient, uint256 amount) external;
    function executeExit(address owner) external;
    function cancelExit() external;
}
