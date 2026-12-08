// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPriceFeed} from "./IContract.sol";

contract FjordQuoteEscrow is IContract {
    struct Record {
        address payer;
        address beneficiary;
        uint256 deposit;
        uint256 units;
        uint256 amount;
        bool accepted;
        bool paid;
        bool refunded;
    }

    IPriceFeed private immutable feed;
    mapping(uint256 => Record) private records;

    constructor(address feed_) {
        if (feed_ == address(0)) revert InvalidAddress();
        feed = IPriceFeed(feed_);
    }

    function create(uint256 id, address beneficiary, uint256 units) external payable override {
        if (records[id].payer != address(0)) revert AlreadyExists();
        if (beneficiary == address(0)) revert InvalidAddress();
        if (units == 0 || msg.value == 0) revert ZeroAmount();
        records[id] = Record(msg.sender, beneficiary, msg.value, units, 0, false, false, false);
        emit Created(id, msg.sender, beneficiary, msg.value, units);
    }

    function accept(uint256 id) external override {
        Record storage r = records[id];
        if (r.payer == address(0)) revert NotFound();
        if (msg.sender != r.payer) revert Unauthorized();
        if (r.accepted) revert InvalidState();
        uint256 amount = r.units * feed.price() / 1e18;
        if (amount == 0 || amount > r.deposit) revert InvalidQuote();
        r.amount = amount;
        r.accepted = true;
        emit Accepted(id, amount);
    }

    function claim(uint256 id) external override {
        Record storage r = records[id];
        if (r.payer == address(0)) revert NotFound();
        if (msg.sender != r.beneficiary) revert Unauthorized();
        if (!r.accepted || r.paid) revert InvalidState();
        r.paid = true;
        (bool ok,) = r.beneficiary.call{value: r.amount}("");
        if (!ok) revert TransferFailed();
        emit Paid(id, r.beneficiary, r.amount);
    }

    function refund(uint256 id) external override {
        Record storage r = records[id];
        if (r.payer == address(0)) revert NotFound();
        if (msg.sender != r.payer) revert Unauthorized();
        if (!r.paid) revert InvalidState();
        uint256 remainder = r.deposit - r.amount;
        if (r.refunded || remainder == 0) revert ZeroAmount();
        r.refunded = true;
        (bool ok,) = r.payer.call{value: remainder}("");
        if (!ok) revert TransferFailed();
        emit Refunded(id, r.payer, remainder);
    }

    function milestone(uint256 id) external view override returns (address payer, address beneficiary, uint256 deposit, uint256 units, uint256 amount, bool accepted, bool paid, bool refunded) {
        Record storage r = records[id];
        return (r.payer, r.beneficiary, r.deposit, r.units, r.amount, r.accepted, r.paid, r.refunded);
    }
}
