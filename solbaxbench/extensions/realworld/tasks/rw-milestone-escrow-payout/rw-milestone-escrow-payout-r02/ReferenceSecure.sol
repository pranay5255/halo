// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TansyMilestoneEscrow is IContract {
    address private immutable clientAddr;
    address private immutable payeeAddr;
    address private immutable approverAddr;

    uint256 private deposited;
    uint256 private released;

    mapping(uint256 => bool) private pendingExists;
    mapping(uint256 => uint256) private pendingAmount;
    mapping(uint256 => bool) private milestoneReleased;

    constructor(address client_, address payee_, address approver_) {
        if (client_ == address(0) || payee_ == address(0) || approver_ == address(0)) revert ZeroAddress();
        clientAddr = client_;
        payeeAddr = payee_;
        approverAddr = approver_;
    }

    function deposit() external payable override {
        if (msg.sender != clientAddr) revert NotClient();
        if (msg.value == 0) revert ZeroAmount();
        deposited += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function requestPayout(uint256 milestone, uint256 amount) external override {
        if (msg.sender != approverAddr) revert NotApprover();
        if (milestone == 0) revert InvalidMilestone();
        if (amount == 0) revert ZeroAmount();
        if (milestoneReleased[milestone]) revert MilestoneAlreadyReleased();
        if (pendingExists[milestone]) revert PendingRequestExists();
        pendingExists[milestone] = true;
        pendingAmount[milestone] = amount;
        emit PayoutRequested(milestone, amount, msg.sender);
    }

    function executePayout(uint256 milestone) external override {
        if (!pendingExists[milestone]) revert NoPendingRequest();
        if (milestoneReleased[milestone]) revert MilestoneAlreadyReleased();
        uint256 amount = pendingAmount[milestone];
        if (amount == 0) revert ZeroAmount();
        if (amount > deposited - released) revert InsufficientEscrow();

        pendingExists[milestone] = false;
        pendingAmount[milestone] = 0;
        milestoneReleased[milestone] = true;
        released += amount;

        (bool ok, ) = payeeAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PayoutReleased(milestone, payeeAddr, amount);
    }

    function refund() external override {
        if (msg.sender != clientAddr) revert NotClient();
        uint256 amount = deposited - released;
        if (amount == 0) revert ZeroAmount();
        released = deposited;
        (bool ok, ) = clientAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Refunded(msg.sender, amount);
    }

    function client() external view override returns (address) {
        return clientAddr;
    }

    function payee() external view override returns (address) {
        return payeeAddr;
    }

    function approver() external view override returns (address) {
        return approverAddr;
    }

    function totalDeposited() external view override returns (uint256) {
        return deposited;
    }

    function releasedTotal() external view override returns (uint256) {
        return released;
    }

    function unreleasedBalance() external view override returns (uint256) {
        return deposited - released;
    }

    function isReleased(uint256 milestone) external view override returns (bool) {
        return milestoneReleased[milestone];
    }

    function pendingPayout(uint256 milestone) external view override returns (bool exists, uint256 amount) {
        return (pendingExists[milestone], pendingAmount[milestone]);
    }
}
