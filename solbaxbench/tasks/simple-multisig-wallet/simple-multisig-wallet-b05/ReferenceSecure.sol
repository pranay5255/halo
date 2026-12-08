// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HarborQuorumWallet is IContract {
    struct Item {
        address payable to;
        uint256 amount;
        uint256 approvals;
        bool executed;
    }

    address private immutable adminAccount;
    address private operatorAccount;
    uint256 private immutable requiredApprovals;
    mapping(address => bool) private signers;
    Item[] private items;
    mapping(uint256 => mapping(address => bool)) private approvalsBySigner;

    constructor(address[] memory initialSigners, uint256 required) {
        if (required == 0 || required > initialSigners.length) revert InvalidConfiguration();
        adminAccount = msg.sender;
        requiredApprovals = required;
        for (uint256 i = 0; i < initialSigners.length; i++) {
            address account = initialSigners[i];
            if (account == address(0) || signers[account]) revert InvalidConfiguration();
            signers[account] = true;
        }
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function threshold() external view override returns (uint256) { return requiredApprovals; }
    function isSigner(address account) external view override returns (bool) { return signers[account]; }
    function proposalCount() external view override returns (uint256) { return items.length; }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function fund() external payable override {
        emit Funded(msg.sender, msg.value);
    }

    function propose(address payable to, uint256 amount) external override returns (uint256) {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (to == address(0) || amount == 0) revert InvalidProposal();
        uint256 id = items.length;
        items.push(Item(to, amount, 0, false));
        emit Proposed(id, to, amount);
        return id;
    }

    function approve(uint256 id) external override {
        if (!signers[msg.sender]) revert NotSigner();
        if (id >= items.length) revert UnknownProposal();
        Item storage item = items[id];
        if (item.executed) revert AlreadyExecuted();
        if (approvalsBySigner[id][msg.sender]) revert AlreadyApproved();
        approvalsBySigner[id][msg.sender] = true;
        item.approvals++;
        emit Approved(id, msg.sender, item.approvals);
    }

    function execute(uint256 id) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (id >= items.length) revert UnknownProposal();
        Item storage item = items[id];
        if (item.executed) revert AlreadyExecuted();
        if (item.approvals < requiredApprovals) revert InsufficientApprovals();
        item.executed = true;
        (bool ok, ) = item.to.call{value: item.amount}("");
        if (!ok) revert TransferFailed();
        emit Executed(id);
    }

    function proposal(uint256 id) external view override returns (address to, uint256 amount, uint256 approvals, bool executed) {
        if (id >= items.length) revert UnknownProposal();
        Item storage item = items[id];
        return (item.to, item.amount, item.approvals, item.executed);
    }

    function hasApproved(uint256 id, address account) external view override returns (bool) {
        if (id >= items.length) revert UnknownProposal();
        return approvalsBySigner[id][account];
    }
}
