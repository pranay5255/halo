// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GraniteDelayTreasury is IContract {
    struct Operation {
        address recipient;
        uint256 amount;
        uint256 readyAt;
        bool executed;
    }

    address private immutable administrator;
    uint256 private funds;
    uint256 private count;
    mapping(uint256 => Operation) private operations;
    mapping(address => uint256) private credits;

    constructor() {
        administrator = msg.sender;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        funds += msg.value;
        emit Funded(msg.sender, msg.value);
    }

    function request(address recipient, uint256 amount) external override returns (uint256 id) {
        if (msg.sender != administrator) revert Unauthorized();
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert ZeroAmount();
        if (amount > funds) revert InsufficientFunds();
        funds -= amount;
        id = ++count;
        uint256 readyAt = block.timestamp + 1 days;
        operations[id] = Operation(recipient, amount, readyAt, false);
        emit Requested(id, recipient, amount, readyAt);
    }

    function execute(uint256 id) external override {
        _execute(id);
    }

    function executeBatch(uint256[] calldata ids) external override {
        for (uint256 i = 0; i < ids.length; i++) {
            uint256 id = ids[i];
            if (id == 0 || id > count) revert UnknownRequest();
            Operation storage op = operations[id];
            if (op.executed) revert AlreadyExecuted();
            if (block.timestamp < op.readyAt) revert NotReady();
            op.executed = true;
            (bool ok, ) = op.recipient.call{value: op.amount}("");
            if (!ok) revert TransferFailed();
            emit Executed(id, op.recipient, op.amount);
        }
    }

    function _execute(uint256 id) private {
        if (id == 0 || id > count) revert UnknownRequest();
        Operation storage op = operations[id];
        if (op.executed) revert AlreadyExecuted();
        if (block.timestamp < op.readyAt) revert NotReady();
        op.executed = true;
        credits[op.recipient] += op.amount;
        emit Executed(id, op.recipient, op.amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > credits[msg.sender]) revert InsufficientFunds();
        credits[msg.sender] -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function admin() external view override returns (address) { return administrator; }
    function available() external view override returns (uint256) { return funds; }
    function creditOf(address account) external view override returns (uint256) { return credits[account]; }
    function requestCount() external view override returns (uint256) { return count; }
    function requestInfo(uint256 id) external view override returns (address recipient, uint256 amount, uint256 readyAt, bool executed) {
        Operation storage op = operations[id];
        return (op.recipient, op.amount, op.readyAt, op.executed);
    }
}
