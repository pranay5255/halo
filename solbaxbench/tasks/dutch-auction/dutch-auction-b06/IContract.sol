// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroQuantity();
    error QuantityTooLarge();
    error InventoryExhausted();
    error InsufficientPayment();
    error RefundFailed();

    event LotBatchPurchased(address indexed buyer, uint256 totalQuantity, uint256 totalCost, uint256 refunded);

    function saleStart() external view returns (uint256);
    function currentPrice() external view returns (uint256);
    function remainingLots() external view returns (uint256);
    function buyBatch(uint256[] calldata quantities) external payable;
}
