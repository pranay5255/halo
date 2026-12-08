// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WillowExitLedger is IContract {
    struct Exit { address payable recipient; uint256 amount; }
    mapping(address => uint256) private credits;
    mapping(address => Exit) private exits;

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        credits[msg.sender] += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function creditOf(address account) external view override returns (uint256) {
        return credits[account];
    }

    function pendingOf(address account) external view override returns (address recipient, uint256 amount) {
        Exit storage item = exits[account];
        return (item.recipient, item.amount);
    }

    function requestExit(address payable recipient, uint256 amount) external override {
        if (exits[msg.sender].amount != 0) revert PendingExit();
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert ZeroAmount();
        if (amount > credits[msg.sender]) revert InsufficientCredit();
        credits[msg.sender] -= amount;
        exits[msg.sender] = Exit(recipient, amount);
        emit ExitRequested(msg.sender, recipient, amount);
    }

    function executeExit(address owner) external override {
        if (msg.sender != owner) revert NotOwner();
        Exit memory item = exits[owner];
        if (item.amount == 0) revert NoPendingExit();
        delete exits[owner];
        (bool ok, ) = item.recipient.call{value: item.amount}("");
        if (!ok) revert TransferFailed();
        emit ExitExecuted(owner, item.recipient, item.amount);
    }

    function cancelExit() external override {
        Exit memory item = exits[msg.sender];
        if (item.amount == 0) revert NoPendingExit();
        delete exits[msg.sender];
        credits[msg.sender] += item.amount;
        emit ExitCancelled(msg.sender, item.amount);
    }
}
