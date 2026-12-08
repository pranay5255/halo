// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract LindenTriplePaymentDesk is IContract {
    address[3] private recipients;
    mapping(address => uint256) private credits;
    mapping(address => uint256) private pending;

    constructor(address a, address b, address c) {
        if (a == address(0) || b == address(0) || c == address(0) || a == b || a == c || b == c) revert InvalidRecipients();
        recipients = [a, b, c];
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 share = msg.value / 3;
        credits[recipients[0]] += share + msg.value % 3;
        credits[recipients[1]] += share;
        credits[recipients[2]] += share;
        emit Funded(msg.sender, msg.value);
    }

    function request() external override {
        if (pending[msg.sender] != 0) revert AlreadyPending();
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert NoCredit();
        credits[msg.sender] = 0;
        pending[msg.sender] = amount;
        emit Requested(msg.sender, amount);
    }

    function execute(address recipient_) external override {
        uint256 amount = pending[recipient_];
        if (amount == 0) revert NoPending();
        pending[recipient_] = 0;
        (bool ok, ) = recipient_.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Executed(recipient_, amount);
    }

    function recipient(uint256 index) external view override returns (address) {
        if (index >= 3) revert InvalidIndex();
        return recipients[index];
    }

    function creditOf(address account) external view override returns (uint256) {
        return credits[account];
    }

    function pendingOf(address account) external view override returns (uint256) {
        return pending[account];
    }
}
