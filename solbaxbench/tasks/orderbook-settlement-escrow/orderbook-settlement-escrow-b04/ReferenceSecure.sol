// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract RookeryOrderEscrow is IContract {
    struct OrderData { address buyer; address seller; uint64 remaining; }
    address private immutable administrator;
    address private currentOperator;
    uint256 private nextId = 1;
    mapping(address => uint256) private credits;
    mapping(uint256 => OrderData) private orders;

    constructor(address initialOperator) {
        if (initialOperator == address(0)) revert InvalidAddress();
        administrator = msg.sender;
        currentOperator = initialOperator;
    }

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }

    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert InvalidAddress();
        currentOperator = next;
        emit OperatorChanged(next);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        credits[msg.sender] += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function creditOf(address account) external view override returns (uint256) { return credits[account]; }

    function openOrder(address seller, uint256 amount) external override returns (uint256) {
        if (seller == address(0) || seller == msg.sender) revert InvalidAddress();
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint64).max) revert AmountTooLarge();
        if (amount > credits[msg.sender]) revert InsufficientCredit();
        credits[msg.sender] -= amount;
        uint256 id = nextId++;
        uint64 reserved = uint64(amount);
        orders[id] = OrderData(msg.sender, seller, reserved);
        emit OrderOpened(id, msg.sender, seller, reserved);
        return id;
    }

    function order(uint256 id) external view override returns (address buyer, address seller, uint64 remaining) {
        OrderData storage o = orders[id];
        return (o.buyer, o.seller, o.remaining);
    }

    function settle(uint256 id, uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        OrderData storage o = orders[id];
        if (o.buyer == address(0)) revert UnknownOrder();
        if (amount == 0) revert ZeroAmount();
        if (amount > type(uint64).max) revert AmountTooLarge();
        uint64 part = uint64(amount);
        if (part > o.remaining) revert InsufficientReserve();
        o.remaining -= part;
        credits[o.seller] += part;
        emit Settled(id, o.seller, part);
    }

    function cancel(uint256 id) external override {
        OrderData storage o = orders[id];
        if (o.buyer == address(0)) revert UnknownOrder();
        if (msg.sender != o.buyer) revert Unauthorized();
        uint64 remaining = o.remaining;
        if (remaining == 0) revert InsufficientReserve();
        o.remaining = 0;
        credits[o.buyer] += remaining;
        emit Cancelled(id, o.buyer, remaining);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > credits[msg.sender]) revert InsufficientCredit();
        credits[msg.sender] -= amount;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }
}
