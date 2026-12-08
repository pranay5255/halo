// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract LaurelDisbursementDesk is IContract {
    struct Entry {
        address recipient;
        uint256 amount;
        bool executed;
    }

    address private immutable requestRole;
    address private immutable executeRole;
    uint256 private next = 1;
    mapping(uint256 => Entry) private entries;

    constructor(address requester_, address executor_) {
        if (requester_ == address(0) || executor_ == address(0)) revert InvalidAddress();
        requestRole = requester_;
        executeRole = executor_;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function requester() external view override returns (address) {
        return requestRole;
    }

    function executor() external view override returns (address) {
        return executeRole;
    }

    function nextId() external view override returns (uint256) {
        return next;
    }

    function request(address recipient, uint256 amount) external override returns (uint256) {
        if (msg.sender != requestRole) revert Unauthorized();
        if (recipient == address(0)) revert InvalidAddress();
        if (amount == 0) revert ZeroAmount();
        uint256 id = next++;
        entries[id] = Entry(recipient, amount, false);
        emit Requested(id, recipient, amount);
        return id;
    }

    function getRequest(uint256 id) external view override returns (address recipient, uint256 amount, bool executed) {
        Entry storage entry = entries[id];
        return (entry.recipient, entry.amount, entry.executed);
    }

    function execute(uint256 id) external override {
        if (msg.sender != executeRole) revert Unauthorized();
        Entry storage entry = entries[id];
        if (entry.recipient == address(0)) revert UnknownRequest();
        if (entry.executed) revert AlreadyExecuted();
        entry.executed = true;
        (bool ok, ) = entry.recipient.call{value: entry.amount}("");
        if (!ok) revert PaymentFailed();
        emit Executed(id, entry.recipient, entry.amount);
    }
}
