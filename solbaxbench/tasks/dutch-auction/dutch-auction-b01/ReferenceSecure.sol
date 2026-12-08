// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract EmberLotAuction is IContract {
    uint256 private constant START_PRICE = 0.5 ether;
    uint256 private constant END_PRICE = 0.05 ether;
    uint256 private constant DURATION = 1 days;
    uint256 private constant INVENTORY = 100;
    uint256 private constant CAP = 2 ether;

    uint256 private immutable startedAt;
    uint256 private remainingLots;
    uint256 private total;
    mapping(address => uint256) private contributed;
    mapping(address => uint256) private purchased;

    constructor() {
        startedAt = block.timestamp;
        remainingLots = INVENTORY;
    }

    function buy(uint256 quantity) external payable override {
        if (quantity == 0) revert ZeroQuantity();
        if (quantity > remainingLots) revert SoldOut();
        uint256 price = currentPrice();
        uint256 required = price * quantity;
        if (msg.value < required) revert InsufficientPayment(required, msg.value);
        uint256 attempted = contributed[msg.sender] + msg.value;
        if (attempted > CAP) revert ExceedsAccountCap(CAP, attempted);

        remainingLots -= quantity;
        purchased[msg.sender] += quantity;
        contributed[msg.sender] += msg.value;
        total += msg.value;

        uint256 refund = msg.value - required;
        if (refund > 0) {
            (bool ok, ) = msg.sender.call{value: refund}("");
            if (!ok) revert RefundFailed();
        }
        emit Purchased(msg.sender, quantity, price, refund);
    }

    function currentPrice() public view override returns (uint256) {
        if (block.timestamp <= startedAt) return START_PRICE;
        uint256 elapsed = block.timestamp - startedAt;
        if (elapsed >= DURATION) return END_PRICE;
        return START_PRICE - ((START_PRICE - END_PRICE) * elapsed) / DURATION;
    }

    function remaining() external view override returns (uint256) {
        return remainingLots;
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function purchasedOf(address account) external view override returns (uint256) {
        return purchased[account];
    }

    function totalContributed() external view override returns (uint256) {
        return total;
    }

    function accountCap() external view override returns (uint256) {
        return CAP;
    }

    function startPrice() external view override returns (uint256) {
        return START_PRICE;
    }

    function endPrice() external view override returns (uint256) {
        return END_PRICE;
    }

    function auctionStart() external view override returns (uint256) {
        return startedAt;
    }

    function auctionDuration() external view override returns (uint256) {
        return DURATION;
    }
}
