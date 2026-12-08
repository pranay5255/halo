// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error InvalidRecipient();
    error ZeroAmount();
    error InsufficientFunds();
    error UnknownRequest();
    error AlreadyExecuted();
    error NotReady();
    error TransferFailed();

    event Funded(address indexed sender, uint256 amount);
    event Requested(uint256 indexed id, address indexed recipient, uint256 amount, uint256 readyAt);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function fund() external payable;
    function request(address recipient, uint256 amount) external returns (uint256 id);
    function execute(uint256 id) external;
    function executeBatch(uint256[] calldata ids) external;
    function withdraw(uint256 amount) external;
    function admin() external view returns (address);
    function available() external view returns (uint256);
    function creditOf(address account) external view returns (uint256);
    function requestCount() external view returns (uint256);
    function requestInfo(uint256 id) external view returns (address recipient, uint256 amount, uint256 readyAt, bool executed);
}
