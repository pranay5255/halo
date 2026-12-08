// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GildedThroneSeat is IContract {
    address private currentHolder;
    uint256 private currentBid;
    address private pendingBidderAddr;
    uint256 private pendingBidAmount;
    bool private pendingExists;
    mapping(address => uint256) private refunds;

    function requestBid() external payable override {
        uint256 required = currentBid + 1;
        if (msg.value < required) revert BidTooLow(required);
        if (pendingExists) {
            refunds[pendingBidderAddr] += pendingBidAmount;
            emit RefundCredited(pendingBidderAddr, pendingBidAmount);
        }
        pendingBidderAddr = msg.sender;
        pendingBidAmount = msg.value;
        pendingExists = true;
        emit BidRequested(msg.sender, msg.value);
    }

    function executeBid() external override {
        if (!pendingExists) revert NoPendingBid();
        address bidder = pendingBidderAddr;
        uint256 amount = pendingBidAmount;
        address previous = currentHolder;
        uint256 previousBid = currentBid;
        pendingBidderAddr = address(0);
        pendingBidAmount = 0;
        pendingExists = false;
        if (previous != address(0)) {
            (bool ok, ) = previous.call{value: previousBid}("");
            if (!ok) revert TransferFailed();
        }
        currentHolder = bidder;
        currentBid = amount;
        emit SeatTaken(bidder, amount, previous);
    }

    function withdrawRefund() external override {
        uint256 amount = refunds[msg.sender];
        if (amount == 0) revert ZeroAmount();
        refunds[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundWithdrawn(msg.sender, amount);
    }

    function holder() external view override returns (address) {
        return currentHolder;
    }

    function topBid() external view override returns (uint256) {
        return currentBid;
    }

    function pendingBidder() external view override returns (address) {
        return pendingBidderAddr;
    }

    function pendingAmount() external view override returns (uint256) {
        return pendingBidAmount;
    }

    function hasPendingBid() external view override returns (bool) {
        return pendingExists;
    }

    function refundOf(address account) external view override returns (uint256) {
        return refunds[account];
    }
}
