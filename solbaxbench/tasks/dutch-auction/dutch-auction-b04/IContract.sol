// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error SoldOut();
    error InsufficientPayment();
    error OrderNotFound();
    error OrderAlreadyExecuted();
    error OrderAlreadyCancelled();
    error OrderLocked();
    error TransferFailed();

    event PurchaseRequested(uint256 indexed orderId, address indexed buyer, uint256 amountPaid, uint256 unlockTime, uint256 priceAtRequest);
    event PurchaseExecuted(uint256 indexed orderId, address indexed buyer, uint256 finalPrice, uint256 refund);
    event PurchaseCancelled(uint256 indexed orderId, address indexed buyer, uint256 refund);

    function MAX_LOTS() external view returns (uint256);
    function START_PRICE() external view returns (uint256);
    function END_PRICE() external view returns (uint256);
    function SALE_DURATION() external view returns (uint256);
    function LOCK_DELAY() external view returns (uint256);
    function soldLots() external view returns (uint256);
    function nextOrderId() external view returns (uint256);
    function currentPrice() external view returns (uint256);
    function requestPurchase() external payable returns (uint256 orderId);
    function executePurchase(uint256 orderId) external;
    function cancelPurchase(uint256 orderId) external;
    function getOrder(uint256 orderId) external view returns (address buyer, uint256 amountPaid, uint256 unlockTime, bool executed, bool cancelled);
}
