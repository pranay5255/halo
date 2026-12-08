// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfig();
    error Unauthorized();
    error AlreadyLaunched();
    error NotLaunched();
    error InvalidQuantity();
    error InsufficientInventory();
    error InsufficientPayment();
    error NothingToClaim();
    error InvalidAmount();
    error TransferFailed();
    event Launched(uint256 timestamp);
    event Purchased(address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event RefundClaimed(address indexed buyer, uint256 amount);
    event Collected(uint256 amount);
    function launch() external;
    function price() external view returns (uint256);
    function buy(uint256 quantity) external payable;
    function claimRefund() external;
    function collect(uint256 amount) external;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function remaining() external view returns (uint256);
    function unitsOf(address account) external view returns (uint256);
    function refundOf(address account) external view returns (uint256);
    function proceeds() external view returns (uint256);
    function launchedAt() external view returns (uint256);
}
