// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfiguration();
    error ZeroAmount();
    error UnknownRequest();
    error AlreadyExecuted();
    error NoCredit();
    error TransferFailed();

    event Requested(uint256 indexed id, address indexed payer, uint256 amount, uint256 firstAmount, uint256 secondAmount);
    event Executed(uint256 indexed id, uint256 firstAmount, uint256 secondAmount);
    event Withdrawn(address indexed recipient, uint256 amount);

    function request() external payable returns (uint256 id);
    function execute(uint256 id) external;
    function withdraw() external;
    function requestInfo(uint256 id) external view returns (uint256 amount, uint256 firstAmount, uint256 secondAmount, bool executed);
    function configuration() external view returns (address first, address second, uint256 firstWeight);
    function creditOf(address account) external view returns (uint256);
}
