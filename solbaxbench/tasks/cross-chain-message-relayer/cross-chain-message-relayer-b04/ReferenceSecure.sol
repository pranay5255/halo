// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MeridianTimelockRelay is IContract {
    uint256 private constant TIMELOCK_DELAY = 1 days;

    address private immutable adminAccount;
    address private relayerAccount;
    mapping(uint256 => bool) private sourceDomains;
    mapping(bytes32 => uint256) private pendingUnlock;
    mapping(bytes32 => bool) private executedMessages;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function relayer() external view override returns (address) {
        return relayerAccount;
    }

    function timelockDelay() external view override returns (uint256) {
        return TIMELOCK_DELAY;
    }

    function isSourceDomain(uint256 sourceDomain) external view override returns (bool) {
        return sourceDomains[sourceDomain];
    }

    function pendingUnlockAt(bytes32 id) external view override returns (uint256) {
        return pendingUnlock[id];
    }

    function isExecuted(bytes32 id) external view override returns (bool) {
        return executedMessages[id];
    }

    function setRelayer(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        relayerAccount = account;
        emit RelayerUpdated(account);
    }

    function setSourceDomain(uint256 sourceDomain, bool enabled) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        sourceDomains[sourceDomain] = enabled;
        emit SourceDomainConfigured(sourceDomain, enabled);
    }

    function requestMessage(uint256 sourceDomain, uint256 nonce, bytes calldata payload) external override returns (bytes32 id) {
        if (!sourceDomains[sourceDomain]) revert UnknownSourceDomain();
        id = _messageId(sourceDomain, nonce, payload);
        if (executedMessages[id]) revert MessageAlreadyExecuted();
        if (pendingUnlock[id] != 0) revert MessageAlreadyRequested();
        uint256 unlockAt = block.timestamp + TIMELOCK_DELAY;
        pendingUnlock[id] = unlockAt;
        emit MessageRequested(id, sourceDomain, nonce, payload, unlockAt);
    }

    function executeMessage(uint256 sourceDomain, uint256 nonce, bytes calldata payload) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (!sourceDomains[sourceDomain]) revert UnknownSourceDomain();
        bytes32 id = _messageId(sourceDomain, nonce, payload);
        if (executedMessages[id]) revert MessageAlreadyExecuted();
        uint256 unlockAt = pendingUnlock[id];
        if (unlockAt == 0) revert MessageNotRequested();
        if (block.timestamp < unlockAt) revert TimelockNotElapsed();
        executedMessages[id] = true;
        pendingUnlock[id] = 0;
        emit MessageExecuted(id, sourceDomain, nonce, payload, msg.sender);
    }

    function _messageId(uint256 sourceDomain, uint256 nonce, bytes calldata payload) private pure returns (bytes32) {
        return keccak256(abi.encode(sourceDomain, nonce, payload));
    }
}
