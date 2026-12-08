// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GaleHarborBidStair is IContract {
    address private immutable sellerAddr;
    uint256 private immutable cap;
    uint256 private immutable step;

    mapping(address => uint256) private contributed;
    uint256 private topBid;
    address private topBidder;
    bool private settled;

    constructor(address seller_) {
        sellerAddr = seller_;
        cap = 3 ether;
        step = 1 ether;
    }

    function bid() external payable override {
        if (msg.value == 0) revert ZeroBid();
        uint256 newTotal = contributed[msg.sender] + msg.value;
        if (newTotal > cap) revert CapExceeded(cap);
        uint256 required = topBid + step;
        if (msg.value < required) revert BidTooLow(required);
        contributed[msg.sender] = newTotal;
        if (msg.value > topBid) {
            topBid = msg.value;
            topBidder = msg.sender;
        }
        emit BidPlaced(msg.sender, msg.value, newTotal);
    }

    function settle() external override {
        if (msg.sender != sellerAddr) revert NotSeller();
        if (settled) revert AlreadySettled();
        if (topBid == 0) revert NoBids();
        settled = true;
        address winner = topBidder;
        uint256 winningBid = topBid;
        contributed[winner] = 0;
        emit Settled(winner, winningBid);
        (bool ok, ) = sellerAddr.call{value: winningBid}("");
        if (!ok) revert TransferFailed();
    }

    function claimRefund() external override {
        if (!settled) revert NotSettled();
        if (msg.sender == topBidder) revert NotWinner();
        uint256 amount = contributed[msg.sender];
        if (amount == 0) revert NothingToRefund();
        contributed[msg.sender] = 0;
        emit RefundClaimed(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
    }

    function seller() external view override returns (address) {
        return sellerAddr;
    }

    function capPerAccount() external view override returns (uint256) {
        return cap;
    }

    function minIncrement() external view override returns (uint256) {
        return step;
    }

    function highestBid() external view override returns (uint256) {
        return topBid;
    }

    function highestBidder() external view override returns (address) {
        return topBidder;
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function isSettled() external view override returns (bool) {
        return settled;
    }
}
