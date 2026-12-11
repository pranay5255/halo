// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract PloverQuoteBook is IContract {
    struct OrderData { address owner; uint256 remaining; }
    IERC20 private immutable baseToken;
    IERC20 private immutable quoteToken;
    IPriceFeed private immutable feed;
    mapping(address => mapping(bool => uint256)) private balances;
    mapping(uint256 => OrderData) private orders;
    uint256 private nextId = 1;

    constructor(address base_, address quote_, address feed_) {
        if (base_ == address(0) || quote_ == address(0) || feed_ == address(0) || base_ == quote_) revert InvalidAddress();
        baseToken = IERC20(base_);
        quoteToken = IERC20(quote_);
        feed = IPriceFeed(feed_);
    }

    function deposit(bool isBase, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        IERC20 token = isBase ? baseToken : quoteToken;
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        balances[msg.sender][isBase] += amount;
        emit Deposited(msg.sender, isBase, amount);
    }

    function withdraw(bool isBase, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (balances[msg.sender][isBase] < amount) revert InsufficientBalance();
        balances[msg.sender][isBase] -= amount;
        IERC20 token = isBase ? baseToken : quoteToken;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, isBase, amount);
    }

    function openOrder(uint256 amount) external override returns (uint256 id) {
        if (amount == 0) revert ZeroAmount();
        if (balances[msg.sender][true] < amount) revert InsufficientBalance();
        balances[msg.sender][true] -= amount;
        id = nextId++;
        orders[id] = OrderData(msg.sender, amount);
        emit Opened(id, msg.sender, amount);
    }

    function cancelOrder(uint256 id) external override {
        OrderData storage item = orders[id];
        uint256 amount = item.remaining;
        if (amount == 0) revert InvalidOrder();
        if (item.owner != msg.sender) revert NotOwner();
        item.remaining = 0;
        balances[msg.sender][true] += amount;
        emit Cancelled(id, amount);
    }

    function fillOrder(uint256 id, uint256 amount, uint256 maxQuote) external override {
        if (amount == 0) revert ZeroAmount();
        OrderData storage item = orders[id];
        if (item.remaining == 0 || amount > item.remaining) revert InvalidOrder();
        uint256 p = feed.price();
        uint256 quote = amount * p / 1e18;
        if (p == 0 || quote == 0) revert InvalidPrice();
        if (quote > maxQuote) revert QuoteLimit();
        if (balances[msg.sender][false] < quote) revert InsufficientBalance();
        item.remaining -= amount;
        balances[msg.sender][false] -= quote;
        balances[item.owner][false] += quote;
        balances[msg.sender][true] += amount;
        emit Filled(id, msg.sender, amount, quote);
    }

    function balanceOf(address account, bool isBase) external view override returns (uint256) {
        return balances[account][isBase];
    }

    function order(uint256 id) external view override returns (address owner, uint256 remaining) {
        OrderData storage item = orders[id];
        return (item.owner, item.remaining);
    }

    function nextOrderId() external view override returns (uint256) { return nextId; }
}
