// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PinewardApprovalWallet is IContract {
    struct Payment {
        address payable recipient;
        uint256 amount;
        uint256 approvals;
        bool executed;
    }

    mapping(address => address) private signers;
    uint256 private immutable requiredApprovals;
    Payment[] private payments;
    mapping(uint256 => mapping(address => bool)) private approvalsByAccount;

    constructor(address[] memory members, uint256 required) {
        if (members.length == 0 || required == 0 || required > members.length) revert InvalidConfiguration();
        for (uint256 i = 0; i < members.length; i++) {
            address member = members[i];
            if (member == address(0) || signers[member] != address(0)) revert InvalidConfiguration();
            signers[member] = member;
        }
        requiredApprovals = required;
    }

    function fund() external payable override {
        emit Funded(msg.sender, msg.value);
    }

    function isSigner(address account) external view override returns (bool) {
        return signers[account] != address(0);
    }

    function threshold() external view override returns (uint256) {
        return requiredApprovals;
    }

    function paymentCount() external view override returns (uint256) {
        return payments.length;
    }

    function requestPayment(address payable to, uint256 amount) external override returns (uint256 id) {
        if (msg.sender != signers[msg.sender]) revert NotSigner();
        if (to == address(0) || amount == 0) revert InvalidPayment();
        id = payments.length;
        payments.push(Payment(to, amount, 0, false));
        emit PaymentRequested(id, msg.sender, to, amount);
    }

    function approvePayment(uint256 id) external override {
        if (msg.sender != signers[msg.sender]) revert NotSigner();
        if (id >= payments.length) revert UnknownPayment();
        Payment storage p = payments[id];
        if (p.executed) revert AlreadyExecuted();
        if (approvalsByAccount[id][msg.sender]) revert AlreadyApproved();
        approvalsByAccount[id][msg.sender] = true;
        p.approvals += 1;
        emit PaymentApproved(id, msg.sender, p.approvals);
    }

    function executePayment(uint256 id) external override {
        if (id >= payments.length) revert UnknownPayment();
        Payment storage p = payments[id];
        if (p.executed) revert AlreadyExecuted();
        if (p.approvals < requiredApprovals) revert InsufficientApprovals();
        p.executed = true;
        (bool ok, ) = p.recipient.call{value: p.amount}("");
        if (!ok) revert TransferFailed();
        emit PaymentExecuted(id, p.recipient, p.amount);
    }

    function payment(uint256 id) external view override returns (address recipient, uint256 amount, uint256 approvals, bool executed) {
        if (id >= payments.length) revert UnknownPayment();
        Payment storage p = payments[id];
        return (p.recipient, p.amount, p.approvals, p.executed);
    }

    function approved(uint256 id, address account) external view override returns (bool) {
        if (id >= payments.length) revert UnknownPayment();
        return approvalsByAccount[id][account];
    }
}
