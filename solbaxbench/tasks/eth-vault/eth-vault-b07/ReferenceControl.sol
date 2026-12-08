// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPriceFeed} from "./IContract.sol";

contract QuartzExchangeReserve is IContract {
    IPriceFeed private immutable feed;
    mapping(address => uint256) private credits;
    uint256 private total;

    constructor(address feed_) {
        if (feed_ == address(0)) revert InvalidFeed();
        feed = IPriceFeed(feed_);
    }

    function depositQuote() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 price = feed.latestPrice();
        if (price == 0) revert InvalidPrice();
        uint256 units = msg.value * price / 1e18;
        if (units == 0) revert ZeroOutput();
        credits[msg.sender] += units;
        total += units;
        emit Deposited(msg.sender, msg.value, units, price);
    }

    function redeemQuote(uint256 units) external override {
        if (units == 0) revert ZeroAmount();
        uint256 balance = credits[msg.sender];
        if (units > balance) revert InsufficientCredit();
        uint256 price = feed.latestPrice();
        if (price == 0) revert InvalidPrice();
        uint256 amount = units * 1e18 / price;
        if (amount == 0) revert ZeroOutput();
        if (amount > address(this).balance) revert InsufficientLiquidity();
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        credits[msg.sender] = balance - units;
        total -= units;
        emit Redeemed(msg.sender, units, amount, price);
    }

    function creditOf(address account) external view override returns (uint256) {
        return credits[account];
    }

    function totalCredit() external view override returns (uint256) {
        return total;
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }
}
