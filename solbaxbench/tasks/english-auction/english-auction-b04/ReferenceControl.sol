// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract NorthlightTimelockAuction is IContract {
    uint256 private constant DELAY = 1 hours;

    address private sellerAddr;
    bool private initialized;
    bool private active;
    uint256 private endsAt;
    address private topBidder;
    uint256 private topBid;
    bool private requested;
    uint256 private requestedAt;
    bool private settled;

    function initialize() external override {
        if (initialized) revert AlreadyInitialized();
        initialized = true;
        sellerAddr = msg.sender;
        emit Initialized(msg.sender);
    }

    function fund() external payable override {
        if (!initialized) revert NotInitialized();
        if (msg.sender != sellerAddr) revert NotSeller();
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function startAuction(uint256 duration) external override {
        if (!initialized) revert NotInitialized();
        if (msg.sender != sellerAddr) revert NotSeller();
        if (active) revert AuctionAlreadyActive();
        if (duration == 0) revert InvalidDuration();
        active = true;
        endsAt = block.timestamp + duration;
        emit AuctionStarted(endsAt);
    }

    function bid() external payable override {
        if (!initialized) revert NotInitialized();
        if (!active) revert AuctionNotActive();
        if (block.timestamp >= endsAt) revert AuctionEnded();
        if (msg.value == 0) revert ZeroBid();
        if (topBidder != address(0) && msg.value <= topBid) revert BidTooLow();

        address previous = topBidder;
        uint256 previousAmount = topBid;
        topBidder = msg.sender;
        topBid = msg.value;

        if (previous != address(0)) {
            (bool ok, ) = previous.call{value: previousAmount}("");
            if (!ok) revert RefundFailed();
            emit PreviousBidRefunded(previous, previousAmount);
        }
        emit BidPlaced(msg.sender, msg.value);
    }

    function requestSettlement() external override {
        if (!initialized) revert NotInitialized();
        if (msg.sender != sellerAddr) revert NotSeller();
        if (!active) revert AuctionNotActive();
        if (block.timestamp < endsAt) revert AuctionEnded();
        if (requested) revert SettlementNotRequested();
        if (settled) revert AlreadySettled();
        requested = true;
        requestedAt = block.timestamp;
        emit SettlementRequested(requestedAt);
    }

    function executeSettlement() external override {
        if (!initialized) revert NotInitialized();
        if (!active) revert AuctionNotActive();
        if (block.timestamp < endsAt) revert AuctionEnded();
        if (!requested) revert SettlementNotRequested();
        if (settled) revert AlreadySettled();
        if (block.timestamp < requestedAt + DELAY) revert SettlementTooEarly();
        if (topBidder == address(0)) revert NoBids();

        address winner = topBidder;
        uint256 amount = topBid;

        (bool ok, ) = sellerAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();

        settled = true;
        active = false;
        topBidder = address(0);
        topBid = 0;
        emit Settled(winner, amount);
    }

    function seller() external view override returns (address) {
        return sellerAddr;
    }

    function isInitialized() external view override returns (bool) {
        return initialized;
    }

    function isActive() external view override returns (bool) {
        return active;
    }

    function endTime() external view override returns (uint256) {
        return endsAt;
    }

    function highestBidder() external view override returns (address) {
        return topBidder;
    }

    function highestBid() external view override returns (uint256) {
        return topBid;
    }

    function settlementRequested() external view override returns (bool) {
        return requested;
    }

    function settlementRequestedAt() external view override returns (uint256) {
        return requestedAt;
    }

    function isSettled() external view override returns (bool) {
        return settled;
    }

    function settlementDelay() external view override returns (uint256) {
        return DELAY;
    }
}
