// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SableTierAuction is IContract {
    uint256 private constant START_PRICE = 1 ether;
    uint256 private constant FLOOR_PRICE = 0.1 ether;
    uint256 private constant DURATION = 1 days;
    uint256 private constant INVENTORY = 1000;
    uint256 private constant TIER_SIZE = 100;
    uint256 private constant NUM_TIERS = 4;

    uint256 private immutable startTime;
    uint256 private sold;
    mapping(address => uint256) private bought;

    constructor() {
        startTime = block.timestamp;
    }

    function currentPrice() public view override returns (uint256) {
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed >= DURATION) {
            return FLOOR_PRICE;
        }
        uint256 drop = ((START_PRICE - FLOOR_PRICE) * elapsed) / DURATION;
        return START_PRICE - drop;
    }

    function remainingInventory() external view override returns (uint256) {
        return INVENTORY - sold;
    }

    function cumulativeBought(address buyer) external view override returns (uint256) {
        return bought[buyer];
    }

    function tierOf(address buyer) external view override returns (uint8) {
        uint256 raw = bought[buyer] / TIER_SIZE;
        if (raw >= NUM_TIERS) {
            raw = NUM_TIERS - 1;
        }
        return uint8(raw);
    }

    function feeBpsForTier(uint8 tier) external view override returns (uint256) {
        if (tier >= NUM_TIERS) revert InvalidTier();
        uint256[4] memory rates = [uint256(500), 300, 150, 0];
        return rates[tier];
    }

    function quote(address buyer, uint256 quantity) external view override returns (uint256 unitPrice, uint256 baseCost, uint256 fee, uint256 totalDue) {
        unitPrice = currentPrice();
        baseCost = uint256(uint64(unitPrice * quantity));
        uint256 raw = bought[buyer] / TIER_SIZE;
        if (raw >= NUM_TIERS) {
            raw = NUM_TIERS - 1;
        }
        uint8 tier = uint8(raw);
        uint256[4] memory rates = [uint256(500), 300, 150, 0];
        fee = (baseCost * rates[tier]) / 10000;
        totalDue = baseCost + fee;
    }

    function buy(uint256 quantity) external payable override {
        if (quantity == 0) revert ZeroQuantity();
        if (quantity > INVENTORY - sold) revert ExceedsInventory();

        uint256 unitPrice = currentPrice();
        uint256 baseCost = uint256(uint64(unitPrice * quantity));
        uint256 raw = bought[msg.sender] / TIER_SIZE;
        if (raw >= NUM_TIERS) {
            raw = NUM_TIERS - 1;
        }
        uint8 tier = uint8(raw);
        uint256[4] memory rates = [uint256(500), 300, 150, 0];
        uint256 fee = (baseCost * rates[tier]) / 10000;
        uint256 totalDue = baseCost + fee;

        if (msg.value < totalDue) revert InsufficientPayment();

        sold += quantity;
        bought[msg.sender] += quantity;

        uint256 refund = msg.value - totalDue;
        if (refund > 0) {
            (bool ok, ) = msg.sender.call{value: refund}("");
            if (!ok) revert RefundFailed();
        }

        emit Bought(msg.sender, quantity, unitPrice, baseCost, fee, tier, refund);
    }
}
