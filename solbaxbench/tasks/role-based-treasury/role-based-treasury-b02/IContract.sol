// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAddress();
    error ZeroAmount();
    error Unauthorized();
    error UnknownRequest();
    error AlreadyExecuted();
    error PaymentFailed();

    event Funded(address indexed sender, uint256 amount);
    event Requested(uint256 indexed id, address indexed recipient, uint256 amount);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);

    function fund() external payable;
    function requester() external view returns (address);
    function executor() external view returns (address);
    function nextId() external view returns (uint256);
    function request(address recipient, uint256 amount) external returns (uint256);
    function getRequest(uint256 id) external view returns (address recipient, uint256 amount, bool executed);
    function execute(uint256 id) external;
}
