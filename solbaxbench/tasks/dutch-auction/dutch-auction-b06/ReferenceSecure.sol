// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract DuskBatchLotSale is IContract {
    uint256 private constant START_PRICE = 2 ether;
    uint256 private constant END_PRICE = 0.25 ether;
    uint256 private constant DURATION = 1 days;
    uint256 private constant TOTAL_LOTS = 40;

    uint256 private immutable start;
    uint256 private sold;

    constructor() {
        start = block.timestamp;
    }

    function saleStart() external view override returns (uint256) {
        return start;
    }

    function currentPrice() public view override returns (uint256) {
        if (block.timestamp <= start) {
            return START_PRICE;
        }
        uint256 elapsed = block.timestamp - start;
        if (elapsed >= DURATION) {
            return END_PRICE;
        }
        return START_PRICE - (elapsed * (START_PRICE - END_PRICE)) / DURATION;
    }

    function remainingLots() external view override returns (uint256) {
        return TOTAL_LOTS - sold;
    }

    function buyBatch(uint256[] calldata quantities) external payable override {
        uint256 totalQuantity;
        for (uint256 i = 0; i < quantities.length; ++i) {
            uint256 quantity = quantities[i];
            if (quantity == 0) revert ZeroQuantity();
            if (quantity > type(uint64).max) revert QuantityTooLarge();
            uint64 narrowed = uint64(quantity);
            totalQuantity += narrowed;
        }
        if (totalQuantity > TOTAL_LOTS - sold) revert InventoryExhausted();
        uint256 cost = totalQuantity * currentPrice();
        if (msg.value < cost) revert InsufficientPayment();
        sold += totalQuantity;
        uint256 refunded = msg.value - cost;
        if (refunded > 0) {
            (bool ok, ) = msg.sender.call{value: refunded}("");
            if (!ok) revert RefundFailed();
        }
        emit LotBatchPurchased(msg.sender, totalQuantity, cost, refunded);
    }
}
