// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract SeabrightFeedSale is IContract {
    address private immutable adminAccount;
    address private immutable tokenAddress;
    address private feedAddress;
    uint256 private immutable saleCap;
    uint256 private immutable fixedPrice;
    uint256 private soldAmount;

    constructor(address token_, address feed_, uint256 cap_, uint256 price_) {
        if (token_ == address(0) || feed_ == address(0) || cap_ == 0 || price_ == 0) revert InvalidConfig();
        adminAccount = msg.sender;
        tokenAddress = token_;
        feedAddress = feed_;
        saleCap = cap_;
        fixedPrice = price_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function token() external view override returns (address) { return tokenAddress; }
    function feed() external view override returns (address) { return feedAddress; }
    function cap() external view override returns (uint256) { return saleCap; }
    function tokenPrice() external view override returns (uint256) { return fixedPrice; }
    function sold() external view override returns (uint256) { return soldAmount; }

    function buy() external payable override {
        if (msg.value == 0) revert InvalidAmount();
        uint256 rate = IPriceFeed(feedAddress).price();
        if (rate == 0) revert InvalidAmount();
        uint256 amount = msg.value * rate / fixedPrice;
        if (amount == 0) revert InvalidAmount();
        if (amount > saleCap - soldAmount) revert CapExceeded();
        soldAmount += amount;
        if (!IERC20(tokenAddress).transfer(msg.sender, amount)) revert TransferFailed();
        emit Purchased(msg.sender, msg.value, amount);
    }

    function setFeed(address newFeed) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (newFeed == address(0)) revert InvalidConfig();
        feedAddress = newFeed;
        emit FeedUpdated(newFeed);
    }

    function withdraw(address payable recipient, uint256 amount) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (recipient == address(0) || amount == 0) revert InvalidAmount();
        (bool ok,) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(recipient, amount);
    }
}
