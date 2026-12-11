// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WayfarerMessageRelay is IContract {
    address private immutable adminAccount;
    mapping(address => bool) private relayers;
    mapping(uint256 => bool) private sourceDomains;
    uint256 private capPerAccount;
    mapping(address => uint256) private contributions;
    uint256 private totalMessages;

    constructor(uint256 initialCap) {
        adminAccount = msg.sender;
        capPerAccount = initialCap;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function isRelayer(address account) external view override returns (bool) {
        return relayers[account];
    }

    function isSourceDomain(uint256 domain) external view override returns (bool) {
        return sourceDomains[domain];
    }

    function perAccountCap() external view override returns (uint256) {
        return capPerAccount;
    }

    function contributionCount(address contributor) external view override returns (uint256) {
        return contributions[contributor];
    }

    function messageCount() external view override returns (uint256) {
        return totalMessages;
    }

    function setRelayer(address account, bool allowed) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        relayers[account] = allowed;
        emit RelayerUpdated(account, allowed);
    }

    function addSourceDomain(uint256 domain) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (sourceDomains[domain]) revert DomainAlreadyConfigured();
        sourceDomains[domain] = true;
        emit SourceDomainAdded(domain);
    }

    function removeSourceDomain(uint256 domain) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (!sourceDomains[domain]) revert DomainNotConfigured();
        sourceDomains[domain] = false;
        emit SourceDomainRemoved(domain);
    }

    function setPerAccountCap(uint256 cap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (cap == 0) revert ZeroCap();
        capPerAccount = cap;
        emit PerAccountCapUpdated(cap);
    }

    function relayMessage(uint256 sourceDomain, address contributor, bytes calldata payload) external override {
        if (!relayers[msg.sender]) revert NotRelayer();
        if (!sourceDomains[sourceDomain]) revert DomainNotConfigured();
        if (contributions[contributor] >= capPerAccount) revert CapReached();
        contributions[contributor] += 1;
        totalMessages += 1;
        emit MessageRelayed(sourceDomain, contributor, msg.sender, totalMessages, payload);
    }
}
