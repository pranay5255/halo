// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GalleryPrintSettlement is IContract {
    address private immutable owner = msg.sender;
    struct Order {
        uint32 initial;
        uint32 leftover;
        uint32 price;
        uint32 closedWith;
        uint256 receipts;
        bool closed;
    }
    mapping(uint8 => Order) private orders;
    mapping(address => uint256) private balances;

    function credits(address member) external view override returns (uint256) {
        return balances[member];
    }

    function remaining(uint8 orderId) external view override returns (uint32) {
        return orderId == 1 ? orders[0].leftover : orders[orderId].leftover;
    }

    function proceeds(uint8 orderId) external view override returns (uint256) {
        return orders[orderId].receipts;
    }

    function returned(uint8 orderId) external view override returns (uint32) {
        return orders[orderId].closedWith;
    }

    function deposit(uint64 amount) external override {
        if (amount == 0) revert InvalidFill();
        balances[msg.sender] += amount;
    }

    function open(uint8 orderId, uint32 quantity, uint32 price) external override {
        if (msg.sender != owner) revert OwnerRequired();
        if (orderId > 1 || quantity == 0 || quantity > 90 || price == 0 || orders[orderId].initial != 0) {
            revert InvalidOrder();
        }
        orders[orderId] = Order(quantity, quantity, price, 0, 0, false);
        emit OrderOpened(orderId, quantity, price);
    }

    function fill(uint8 orderId, uint32 quantity) external override {
        Order storage order = orders[orderId];
        if (order.initial == 0 || order.closed) revert InvalidOrder();
        uint256 cost = uint256(quantity) * order.price;
        if (quantity == 0 || quantity > order.leftover || cost > balances[msg.sender]) revert InvalidFill();
        balances[msg.sender] -= cost;
        order.leftover -= quantity;
        order.receipts += cost;
        emit FillRecorded(orderId, quantity, cost);
    }

    function cancel(uint8 orderId) external override returns (uint32 unitsReturned) {
        if (msg.sender != owner) revert OwnerRequired();
        Order storage order = orders[orderId];
        if (order.initial == 0 || order.closed) revert InvalidOrder();
        unitsReturned = order.leftover;
        order.closedWith = unitsReturned;
        order.leftover = 0;
        order.closed = true;
        emit OrderClosed(orderId, unitsReturned);
    }
}
