// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GraniteMilestonePayer is IContract {
    struct Entry {
        address payee;
        uint256 amount;
        bool accepted;
        bool paid;
    }

    address private immutable adminAccount;
    address private operatorAccount;
    mapping(uint256 => Entry) private entries;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function milestone(uint256 id) external view override returns (address payee, uint256 amount, bool accepted, bool paid) {
        Entry storage entry = entries[id];
        return (entry.payee, entry.amount, entry.accepted, entry.paid);
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function open(uint256 id, address payee) external payable override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (payee == address(0)) revert ZeroPayee();
        if (msg.value == 0) revert ZeroAmount();
        if (entries[id].payee != address(0)) revert AlreadyOpened();
        entries[id] = Entry(payee, msg.value, false, false);
        emit Opened(id, payee, msg.value);
    }

    function accept(uint256 id) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        Entry storage entry = entries[id];
        if (entry.payee == address(0)) revert UnknownMilestone();
        if (entry.accepted) revert AlreadyAccepted();
        entry.accepted = true;
        emit Accepted(id);
    }

    function claim(uint256 id) external override {
        Entry storage entry = entries[id];
        if (entry.payee == address(0)) revert UnknownMilestone();
        if (msg.sender != entry.payee) revert NotPayee();
        if (!entry.accepted) revert NotAccepted();
        if (entry.paid) revert AlreadyPaid();
        entry.paid = true;
        (bool ok, ) = payable(entry.payee).call{value: entry.amount}("");
        if (!ok) revert TransferFailed();
        emit Paid(id, entry.payee, entry.amount);
    }
}
