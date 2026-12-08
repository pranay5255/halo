// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract QuillBatchRouter is IContract {
    uint256 private constant TIER1_LIMIT = 1 ether;
    uint256 private constant TIER2_LIMIT = 10 ether;
    uint256 private constant TIER0_BPS = 25;
    uint256 private constant TIER1_BPS = 75;
    uint256 private constant TIER2_BPS = 150;

    IERC20 private immutable token;
    uint256 private collected;

    constructor(address feeToken_) {
        token = IERC20(feeToken_);
    }

    function feeToken() external view override returns (address) {
        return address(token);
    }

    function feeCollectedTotal() external view override returns (uint256) {
        return collected;
    }

    function tierBps(uint256 totalValue) public view override returns (uint8 tier, uint256 bps) {
        if (totalValue < TIER1_LIMIT) return (0, TIER0_BPS);
        if (totalValue < TIER2_LIMIT) return (1, TIER1_BPS);
        return (2, TIER2_BPS);
    }

    function executeBatch(Order[] calldata orders) external payable override {
        uint256 count = orders.length;
        if (count == 0) revert ZeroOrders();
        uint256 total;
        for (uint256 i; i < count; ++i) {
            if (orders[i].price == 0) revert ZeroPrice();
            total += orders[i].price;
        }
        if (msg.value < total) revert UnderfundedBatch(total, msg.value);
        (uint8 tier, uint256 bps) = tierBps(total);
        uint256 feeRequested = total * bps / 10_000;
        uint256 feeReceived;
        if (feeRequested > 0) {
            uint256 before = token.balanceOf(address(this));
            if (!token.transferFrom(msg.sender, address(this), feeRequested)) revert FeeTransferFailed();
            feeReceived = token.balanceOf(address(this)) - before;
        }
        collected += feeReceived;
        uint256 remaining = msg.value;
        for (uint256 i; i < count; ++i) {
            remaining -= orders[i].price;
            (bool ok, ) = orders[i].recipient.call{value: orders[i].price}("");
            if (!ok) revert TransferFailed();
            emit OrderFilled(i, orders[i].recipient, orders[i].price);
        }
        if (remaining > 0) {
            (bool ok, ) = payable(msg.sender).call{value: remaining}("");
            if (!ok) revert TransferFailed();
        }
        emit FeeCollected(msg.sender, feeRequested, feeReceived);
        emit BatchFilled(msg.sender, count, total, feeReceived, tier);
    }
}
