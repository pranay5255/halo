// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error NotEntryPoint();
    error InvalidSigner();
    error InvalidNonce();
    error SessionBudgetExceeded();
    error AccountCapExceeded();
    error ZeroAddress();
    error ZeroAmount();
    error TransferFailed();

    event Funded(address indexed from, uint256 amount);
    event SessionRegistered(address indexed key, uint256 budget);
    event Executed(address indexed to, uint256 value, uint256 indexed nonce);

    function owner() external view returns (address);
    function entryPoint() external view returns (address);
    function accountCap() external view returns (uint256);
    function accountSpent() external view returns (uint256);
    function sessionKey() external view returns (address);
    function sessionBudget() external view returns (uint256);
    function nonce() external view returns (uint256);
    function fund() external payable;
    function registerSession(address key, uint256 budget) external;
    function execute(address payable to, uint256 value, uint256 usedNonce, uint8 v, bytes32 r, bytes32 s) external;
}
