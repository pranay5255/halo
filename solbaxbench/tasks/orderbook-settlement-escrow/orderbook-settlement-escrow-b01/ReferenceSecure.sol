// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MallowFillDesk is IContract {
    struct Order {
        address buyer;
        address seller;
        uint256 remaining;
        uint256 pending;
    }

    mapping(uint256 => Order) private orders;
    uint256 private lastId;

    function openOrder(address seller) external payable override returns (uint256 id) {
        if (seller == address(0) || msg.value == 0) revert InvalidOrder();
        id = ++lastId;
        orders[id] = Order(msg.sender, seller, msg.value, 0);
        emit OrderOpened(id, msg.sender, seller, msg.value);
    }

    function requestFill(uint256 id, uint256 amount) external override {
        Order storage order = orders[id];
        if (order.buyer == address(0)) revert UnknownOrder();
        if (msg.sender != order.seller) revert NotSeller();
        if (order.pending != 0) revert PendingFill();
        if (amount == 0 || amount > order.remaining) revert InvalidAmount();
        order.remaining -= amount;
        order.pending = amount;
        emit FillRequested(id, amount);
    }

    function executeFill(uint256 id) external override {
        Order storage order = orders[id];
        if (order.buyer == address(0)) revert UnknownOrder();
        uint256 amount = order.pending;
        if (amount == 0) revert NoPendingFill();
        order.pending = 0;
        (bool ok,) = order.seller.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit FillExecuted(id, amount);
    }

    function orderInfo(uint256 id) external view override returns (address buyer, address seller, uint256 remaining, uint256 pending) {
        Order storage order = orders[id];
        if (order.buyer == address(0)) revert UnknownOrder();
        return (order.buyer, order.seller, order.remaining, order.pending);
    }
}
