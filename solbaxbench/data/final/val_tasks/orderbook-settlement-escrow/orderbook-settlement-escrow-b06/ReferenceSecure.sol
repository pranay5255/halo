// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract RowanOrderEscrow is IContract {
    struct Order {
        address maker;
        uint256 unitPriceWei;
        uint128 remainingUnits;
        uint256 remainingEscrow;
        bool isOpen;
    }

    mapping(uint256 => Order) private orders;
    uint256 private nextId = 1;

    function openOrder(uint128 totalUnits, uint256 unitPriceWei) external payable override returns (uint256 orderId) {
        if (totalUnits == 0) revert ZeroUnits();
        if (unitPriceWei == 0) revert ZeroPrice();

        uint256 requiredEscrow = uint256(totalUnits) * unitPriceWei;
        if (msg.value != requiredEscrow) revert IncorrectEscrow();

        orderId = nextId;
        nextId = orderId + 1;

        orders[orderId] = Order({
            maker: msg.sender,
            unitPriceWei: unitPriceWei,
            remainingUnits: totalUnits,
            remainingEscrow: requiredEscrow,
            isOpen: true
        });

        emit OrderOpened(orderId, msg.sender, totalUnits, unitPriceWei, requiredEscrow);
    }

    function batchSettle(
        uint256[] calldata orderIds,
        uint128[] calldata fillUnits,
        address payable[] calldata sellers
    ) external override {
        uint256 length = orderIds.length;
        if (length == 0) revert EmptyBatch();
        if (fillUnits.length != length || sellers.length != length) revert ArrayLengthMismatch();

        for (uint256 i = 0; i < length; i++) {
            uint128 fill = fillUnits[i];
            if (fill == 0) revert ZeroUnits();

            Order storage order = orders[orderIds[i]];
            if (!order.isOpen) revert OrderClosed();
            if (fill > order.remainingUnits) revert Overfill();

            uint256 payout = uint256(fill) * order.unitPriceWei;
            order.remainingUnits -= fill;
            order.remainingEscrow -= payout;
            if (order.remainingUnits == 0) {
                order.isOpen = false;
            }

            (bool ok, ) = sellers[i].call{value: payout}("");
            if (!ok) revert TransferFailed();

            emit OrderSettled(orderIds[i], order.maker, sellers[i], fill, payout, order.remainingUnits);
        }
    }

    function cancelOrder(uint256 orderId) external override {
        Order storage order = orders[orderId];
        if (!order.isOpen) revert OrderClosed();
        if (msg.sender != order.maker) revert NotMaker();

        uint256 refund = order.remainingEscrow;
        order.remainingEscrow = 0;
        order.remainingUnits = 0;
        order.isOpen = false;

        (bool ok, ) = payable(msg.sender).call{value: refund}("");
        if (!ok) revert TransferFailed();

        emit OrderCancelled(orderId, msg.sender, refund);
    }

    function getOrder(uint256 orderId)
        external
        view
        override
        returns (address maker, uint256 unitPriceWei, uint128 remainingUnits, uint256 remainingEscrow, bool isOpen)
    {
        Order storage order = orders[orderId];
        return (order.maker, order.unitPriceWei, order.remainingUnits, order.remainingEscrow, order.isOpen);
    }

    function nextOrderId() external view override returns (uint256) {
        return nextId;
    }
}
