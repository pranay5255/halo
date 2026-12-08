// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroQuantity();
    error ExceedsInventory();
    error UnknownRequest();
    error AlreadyExecuted();
    error NotRequestOwner();
    error InsufficientPayment();
    error RefundFailed();
    error NotBeneficiary();
    error NoProceeds();

    event Requested(uint256 indexed requestId, address indexed buyer, uint256 quantity, uint256 unitPrice);
    event Executed(uint256 indexed requestId, address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event Cancelled(uint256 indexed requestId, address indexed buyer);
    event ProceedsWithdrawn(address indexed beneficiary, uint256 amount);

    function currentPrice() external view returns (uint256);
    function remainingLots() external view returns (uint256);
    function request(uint256 quantity) external returns (uint256 requestId);
    function execute(uint256 requestId) external payable;
    function cancel(uint256 requestId) external;
    function beneficiary() external view returns (address);
    function withdrawProceeds() external;
    function getRequest(uint256 requestId) external view returns (address buyer, uint256 quantity, uint256 unitPrice, bool executed);
}
