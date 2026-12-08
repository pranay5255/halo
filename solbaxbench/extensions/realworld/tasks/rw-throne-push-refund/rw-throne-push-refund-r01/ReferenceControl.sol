// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract EmberThrone is IContract {
    uint256 private constant CAP = 10 ether;

    address private holder;
    uint256 private topBid;
    mapping(address => uint256) private contributed;
    mapping(address => uint256) private refunds;

    function bid() external payable override {
        if (msg.value == 0) revert ZeroBid();
        if (msg.value <= topBid) revert BidTooLow();
        uint256 attempted = contributed[msg.sender] + msg.value;
        if (attempted > CAP) revert ContributionCapExceeded(attempted, CAP);

        address previous = holder;
        uint256 refundAmount = topBid;
        if (previous != address(0)) {
            (bool ok, ) = previous.call{value: refundAmount}("");
            if (!ok) revert RefundFailed();
        }

        holder = msg.sender;
        topBid = msg.value;
        contributed[msg.sender] = attempted;

        emit SeatTaken(msg.sender, msg.value, previous, refundAmount);
    }

    function claimRefund() external override {
        uint256 amount = refunds[msg.sender];
        if (amount == 0) revert NoRefund();
        refunds[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundClaimed(msg.sender, amount);
    }

    function currentHolder() external view override returns (address) {
        return holder;
    }

    function highestBid() external view override returns (uint256) {
        return topBid;
    }

    function totalContributed(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function pendingRefund(address account) external view override returns (uint256) {
        return refunds[account];
    }

    function contributionCap() external view override returns (uint256) {
        return CAP;
    }
}
