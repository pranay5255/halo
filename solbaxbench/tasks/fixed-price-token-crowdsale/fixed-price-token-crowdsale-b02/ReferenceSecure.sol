// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BirchPendingTokenSale is IContract {
    struct Order { uint256 amount; uint256 quote; }
    mapping(address => Order) private orders;
    IERC20 private immutable token;
    address private immutable recipient;
    uint256 private immutable cap;
    uint256 private immutable numerator;
    uint256 private immutable denominator;
    uint256 private sold;
    uint256 private reserved;

    constructor(address token_, uint256 cap_, uint256 numerator_, uint256 denominator_) {
        if (token_ == address(0) || cap_ == 0 || numerator_ == 0 || denominator_ == 0) revert InvalidConfig();
        token = IERC20(token_);
        recipient = msg.sender;
        cap = cap_;
        numerator = numerator_;
        denominator = denominator_;
    }

    function request(uint256 amount) external override {
        if (amount == 0) revert InvalidAmount();
        if (orders[msg.sender].amount != 0) revert Pending();
        if (amount > cap - sold - reserved) revert CapExceeded();
        uint256 product = amount * numerator;
        uint256 divisor = denominator;
        uint256 quote = product / divisor;
        if (product % divisor != 0) quote += 1;
        orders[msg.sender] = Order(amount, quote);
        reserved += amount;
        emit Requested(msg.sender, amount, quote);
    }

    function cancel() external override {
        Order memory order = orders[msg.sender];
        if (order.amount == 0) revert NoRequest();
        delete orders[msg.sender];
        reserved -= order.amount;
        emit Cancelled(msg.sender, order.amount);
    }

    function execute() external payable override {
        Order memory order = orders[msg.sender];
        if (order.amount == 0) revert NoRequest();
        if (msg.value != order.quote) revert WrongPayment();
        delete orders[msg.sender];
        reserved -= order.amount;
        sold += order.amount;
        if (!token.transfer(msg.sender, order.amount)) revert TransferFailed();
        (bool ok,) = recipient.call{value: order.quote}("");
        if (!ok) revert TransferFailed();
        emit Executed(msg.sender, order.amount, order.quote);
    }

    function requestOf(address account) external view override returns (uint256 amount, uint256 quote) {
        Order memory order = orders[account];
        return (order.amount, order.quote);
    }

    function totals() external view override returns (uint256, uint256) {
        return (sold, reserved);
    }

    function config() external view override returns (address, address, uint256, uint256, uint256) {
        return (address(token), recipient, cap, numerator, denominator);
    }
}
