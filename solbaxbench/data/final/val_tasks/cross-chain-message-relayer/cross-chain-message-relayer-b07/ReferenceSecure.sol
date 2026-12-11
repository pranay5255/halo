// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MeridianMilestoneRelay is IContract {
    struct Message {
        address recipient;
        uint256 amount;
    }

    address private immutable adminAccount;
    address private attestorAccount;
    mapping(uint32 => bool) private enabledDomains;
    mapping(uint256 => bool) private usedNonces;
    mapping(bytes32 => bool) private milestoneMet;
    mapping(bytes32 => Message) private milestoneMessages;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function attestor() external view override returns (address) {
        return attestorAccount;
    }

    function isSourceDomainEnabled(uint32 domain) external view override returns (bool) {
        return enabledDomains[domain];
    }

    function isNonceUsed(uint256 nonce) external view override returns (bool) {
        return usedNonces[nonce];
    }

    function isMilestoneMet(bytes32 milestoneId) external view override returns (bool) {
        return milestoneMet[milestoneId];
    }

    function escrowBalance() external view override returns (uint256) {
        return address(this).balance;
    }

    function setSourceDomain(uint32 domain, bool enabled) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        enabledDomains[domain] = enabled;
        emit SourceDomainUpdated(domain, enabled);
    }

    function setAttestor(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        attestorAccount = account;
        emit AttestorUpdated(account);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Deposited(msg.sender, msg.value);
    }

    function relayMessage(uint32 sourceDomain, bytes32 milestoneId, address recipient, uint256 amount, uint256 nonce) external override {
        if (!enabledDomains[sourceDomain]) revert DomainNotEnabled();
        if (usedNonces[nonce]) revert DuplicateNonce();
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();
        if (milestoneMessages[milestoneId].recipient != address(0)) revert MilestoneAlreadyBound();
        usedNonces[nonce] = true;
        milestoneMessages[milestoneId] = Message({recipient: recipient, amount: amount});
        emit MessageAccepted(sourceDomain, milestoneId, recipient, amount, nonce);
    }

    function recordMilestone(bytes32 milestoneId) external override {
        if (msg.sender != attestorAccount) revert NotAttestor();
        milestoneMet[milestoneId] = true;
        emit MilestoneRecorded(milestoneId, msg.sender);
    }

    function releaseMilestone(bytes32 milestoneId, address payable recipient, uint256 amount) external override {
        if (!milestoneMet[milestoneId]) revert MilestoneNotMet();
        if (amount == 0) revert ZeroAmount();
        if (amount > address(this).balance) revert InsufficientFunds();
        milestoneMet[milestoneId] = false;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Released(milestoneId, recipient, amount);
    }
}
