// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CinderVeilLotSale is IContract {
    struct Order {
        address buyer;
        uint256 amountPaid;
        uint256 unlockTime;
        bool executed;
        bool cancelled;
    }

    uint256 public constant MAX_LOTS = 5;
    uint256 public constant START_PRICE = 10 ether;
    uint256 public constant END_PRICE = 2 ether;
    uint256 public constant SALE_DURATION = 1 days;
    uint256 public constant LOCK_DELAY = 1 hours;

    uint256 private immutable startTime;
    uint256 private _soldLots;
    uint256 private _nextOrderId;
    mapping(uint256 => Order) private orders;

    constructor() {
        startTime = block.timestamp;
    }

    function soldLots() external view override returns (uint256) {
        return _soldLots;
    }

    function nextOrderId() external view override returns (uint256) {
        return _nextOrderId;
    }

    function currentPrice() public view override returns (uint256) {
        if (block.timestamp >= startTime + SALE_DURATION) {
            return END_PRICE;
        }
        uint256 elapsed = block.timestamp - startTime;
        return START_PRICE - ((START_PRICE - END_PRICE) * elapsed) / SALE_DURATION;
    }

    function requestPurchase() external payable override returns (uint256 orderId) {
        if (_soldLots >= MAX_LOTS) revert SoldOut();
        uint256 price = currentPrice();
        if (msg.value < price) revert InsufficientPayment();
        orderId = _nextOrderId;
        _nextOrderId = orderId + 1;
        orders[orderId] = Order({
            buyer: msg.sender,
            amountPaid: msg.value,
            unlockTime: block.timestamp + LOCK_DELAY,
            executed: false,
            cancelled: false
        });
        emit PurchaseRequested(orderId, msg.sender, msg.value, block.timestamp + LOCK_DELAY, price);
    }

    function executePurchase(uint256 orderId) external override {
        Order storage order = orders[orderId];
        if (order.buyer == address(0)) revert OrderNotFound();
        if (order.executed) revert OrderAlreadyExecuted();
        if (order.cancelled) revert OrderAlreadyCancelled();
        if (block.timestamp < order.unlockTime) revert OrderLocked();
        if (_soldLots >= MAX_LOTS) revert SoldOut();

        uint256 finalPrice = currentPrice();
        if (finalPrice > order.amountPaid) revert InsufficientPayment();
        uint256 refund = order.amountPaid - finalPrice;

        order.executed = true;
        _soldLots += 1;

        if (refund > 0) {
            (bool ok, ) = order.buyer.call{value: refund}("");
            if (!ok) revert TransferFailed();
        }
        emit PurchaseExecuted(orderId, order.buyer, finalPrice, refund);
    }

    function cancelPurchase(uint256 orderId) external override {
        Order storage order = orders[orderId];
        if (order.buyer == address(0)) revert OrderNotFound();
        if (order.executed) revert OrderAlreadyExecuted();
        if (order.cancelled) revert OrderAlreadyCancelled();
        if (block.timestamp >= order.unlockTime) revert OrderLocked();

        order.cancelled = true;
        uint256 refund = order.amountPaid;
        (bool ok, ) = order.buyer.call{value: refund}("");
        if (!ok) revert TransferFailed();
        emit PurchaseCancelled(orderId, order.buyer, refund);
    }

    function getOrder(uint256 orderId) external view override returns (address buyer, uint256 amountPaid, uint256 unlockTime, bool executed, bool cancelled) {
        Order storage order = orders[orderId];
        return (order.buyer, order.amountPaid, order.unlockTime, order.executed, order.cancelled);
    }
}
