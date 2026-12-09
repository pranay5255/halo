// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TernTierSessionAccount is IContract {
    struct KeyBudget {
        bool registered;
        bool enabled;
        address target;
        uint64 expiry;
        uint256 spendLimit;
        uint256 spent;
    }

    uint256 private constant TIER_ONE_VOLUME = 5 ether;
    uint256 private constant TIER_TWO_VOLUME = 20 ether;
    uint256 private constant MAX_LOW_S =
        0x7FFFFFFFFFFFFFFFFFFFFFFFFFFFFFFF5D576E7357A4501DDFE92F46681B20A0;
    bytes32 private constant SESSION_CALL_TYPEHASH = keccak256(
        "SessionCall(address account,uint256 chainId,address key,uint256 nonce,address target,uint256 value,bytes32 dataHash)"
    );

    address private ownerAccount;
    address private immutable entryPointAccount;
    address private immutable recoveryGuardian;
    address private immutable feeRecipientAccount;
    uint64 private immutable recoveryDelaySeconds;

    mapping(address => KeyBudget) private keyBudgets;
    address[] private registeredKeys;
    mapping(address => mapping(uint256 => bool)) private consumedNonces;
    uint256 private settledVolume;

    address private pendingOwner;
    uint64 private recoveryExecutableAt;

    constructor(
        address initialOwner,
        address trustedEntryPoint,
        address recoveryGuardianAddress,
        address feeRecipientAddress,
        uint64 recoveryDelay
    ) {
        if (
            initialOwner == address(0) ||
            trustedEntryPoint == address(0) ||
            recoveryGuardianAddress == address(0) ||
            feeRecipientAddress == address(0)
        ) revert ZeroAddress();
        if (recoveryDelay == 0) revert ZeroDelay();

        ownerAccount = initialOwner;
        entryPointAccount = trustedEntryPoint;
        recoveryGuardian = recoveryGuardianAddress;
        feeRecipientAccount = feeRecipientAddress;
        recoveryDelaySeconds = recoveryDelay;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function entryPoint() external view override returns (address) {
        return entryPointAccount;
    }

    function guardian() external view override returns (address) {
        return recoveryGuardian;
    }

    function feeRecipient() external view override returns (address) {
        return feeRecipientAccount;
    }

    function recoveryDelay() external view override returns (uint64) {
        return recoveryDelaySeconds;
    }

    function totalVolume() external view override returns (uint256) {
        return settledVolume;
    }

    function volumeTier() external view override returns (uint8) {
        return _tierForVolume(settledVolume);
    }

    function quoteFee(uint256 value) external view override returns (uint256 fee, uint8 tier) {
        return _quoteFee(value);
    }

    function sessionKey(address key)
        external
        view
        override
        returns (
            bool registered,
            bool enabled,
            address target,
            uint64 expiry,
            uint256 spendLimit,
            uint256 spent
        )
    {
        KeyBudget storage budget = keyBudgets[key];
        return (
            budget.registered,
            budget.enabled,
            budget.target,
            budget.expiry,
            budget.spendLimit,
            budget.spent
        );
    }

    function isNonceUsed(address key, uint256 nonce) external view override returns (bool) {
        return consumedNonces[key][nonce];
    }

    function hasOpenSessionBudget() external view override returns (bool) {
        return _hasOpenBudget();
    }

    function pendingRecovery()
        external
        view
        override
        returns (address newOwner, uint64 executableAt)
    {
        return (pendingOwner, recoveryExecutableAt);
    }

    function sessionCallDigest(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data
    ) external view override returns (bytes32) {
        return _sessionCallDigest(key, nonce, target, value, data);
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function registerSessionKey(
        address key,
        address target,
        uint64 expiry,
        uint256 spendLimit
    ) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (key == address(0) || target == address(0)) revert ZeroAddress();
        if (spendLimit == 0) revert ZeroAmount();
        if (expiry <= block.timestamp) revert InvalidExpiry();
        if (keyBudgets[key].registered) revert KeyAlreadyRegistered();

        keyBudgets[key] = KeyBudget({
            registered: true,
            enabled: true,
            target: target,
            expiry: expiry,
            spendLimit: spendLimit,
            spent: 0
        });
        registeredKeys.push(key);
        emit SessionKeyRegistered(key, target, expiry, spendLimit);
    }

    function revokeSessionKey(address key) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        KeyBudget storage budget = keyBudgets[key];
        if (!budget.registered || !budget.enabled) revert KeyNotActive();
        budget.enabled = false;
        emit SessionKeyRevoked(key);
    }

    function executeSessionCall(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) external override {
        if (msg.sender != entryPointAccount) revert NotEntryPoint();
        _validateSessionCall(key, nonce, target, value);

        {
            bytes32 digest = _sessionCallDigest(key, nonce, target, value, data);
            if (_recoverSigner(digest, v, r, s) != key) revert InvalidSignature();
        }

        _finishSessionCall(key, nonce, target, value, data);
    }

    function requestOwnerRecovery(address newOwner) external override {
        if (msg.sender != recoveryGuardian) revert NotGuardian();
        if (newOwner == address(0)) revert ZeroAddress();
        if (_hasOpenBudget()) revert OpenSessionBudget();

        uint64 executableAt = uint64(block.timestamp) + recoveryDelaySeconds;
        pendingOwner = newOwner;
        recoveryExecutableAt = executableAt;
        emit RecoveryRequested(newOwner, executableAt);
    }

    function cancelOwnerRecovery() external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        address cancelledOwner = pendingOwner;
        if (cancelledOwner == address(0)) revert NoRecoveryPending();

        pendingOwner = address(0);
        recoveryExecutableAt = 0;
        emit RecoveryCancelled(cancelledOwner);
    }

    function completeOwnerRecovery() external override {
        if (msg.sender != recoveryGuardian) revert NotGuardian();
        address newOwner = pendingOwner;
        if (newOwner == address(0)) revert NoRecoveryPending();
        if (block.timestamp < recoveryExecutableAt) revert RecoveryNotReady();
        if (_hasOpenBudget()) revert OpenSessionBudget();

        address previousOwner = ownerAccount;
        ownerAccount = newOwner;
        pendingOwner = address(0);
        recoveryExecutableAt = 0;
        emit OwnerRecovered(previousOwner, newOwner);
    }

    function _validateSessionCall(
        address key,
        uint256 nonce,
        address target,
        uint256 value
    ) private view {
        KeyBudget storage budget = keyBudgets[key];
        if (!budget.registered || !budget.enabled) revert KeyNotActive();
        if (block.timestamp >= budget.expiry) revert KeyExpired();
        if (target != budget.target) revert TargetNotAllowed();
        if (value == 0) revert ZeroAmount();
        if (consumedNonces[key][nonce]) revert NonceAlreadyUsed();
        if (value > budget.spendLimit - budget.spent) revert SpendLimitExceeded();
    }

    function _finishSessionCall(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data
    ) private {
        (uint256 fee, uint8 tier) = _quoteFee(value);
        _ensureExecutionFunds(value, fee);
        _commitSessionCall(key, nonce, value);

        (bool targetOk, ) = target.call{value: value}(data);
        if (!targetOk) revert TargetCallFailed();

        if (fee != 0) {
            (bool feeOk, ) = feeRecipientAccount.call{value: fee}("");
            if (!feeOk) revert FeeTransferFailed();
        }

        emit SessionCallExecuted(key, nonce, target, value, fee, tier);
    }

    function _ensureExecutionFunds(uint256 value, uint256 fee) private view {
        uint256 available = address(this).balance;
        if (value > available || fee > available - value) revert InsufficientFunds();
    }

    function _commitSessionCall(address key, uint256 nonce, uint256 value) private {
        KeyBudget storage budget = keyBudgets[key];
        consumedNonces[key][nonce] = true;
        budget.spent += value;
        settledVolume += value;
    }

    function _sessionCallDigest(
        address key,
        uint256 nonce,
        address target,
        uint256 value,
        bytes calldata data
    ) private view returns (bytes32) {
        return keccak256(
            abi.encode(
                SESSION_CALL_TYPEHASH,
                address(this),
                block.chainid,
                key,
                nonce,
                target,
                value,
                keccak256(data)
            )
        );
    }

    function _recoverSigner(
        bytes32 digest,
        uint8 v,
        bytes32 r,
        bytes32 s
    ) private pure returns (address) {
        if (v != 27 && v != 28) revert InvalidSignature();
        if (uint256(s) > MAX_LOW_S) revert InvalidSignature();
        return ecrecover(digest, v, r, s);
    }

    function _quoteFee(uint256 value) private view returns (uint256 fee, uint8 tier) {
        tier = _tierForVolume(settledVolume);
        uint256 rate = tier == 0 ? 80 : tier == 1 ? 50 : 25;
        fee = (value / 10000) * rate + ((value % 10000) * rate) / 10000;
    }

    function _tierForVolume(uint256 volume) private pure returns (uint8) {
        if (volume >= TIER_TWO_VOLUME) return 2;
        if (volume >= TIER_ONE_VOLUME) return 1;
        return 0;
    }

    function _hasOpenBudget() private view returns (bool) {
        uint256 length = registeredKeys.length;
        for (uint256 i = 0; i < length; ++i) {
            KeyBudget storage budget = keyBudgets[registeredKeys[i]];
            if (
                budget.enabled &&
                block.timestamp < budget.expiry &&
                budget.spent < budget.spendLimit
            ) return true;
        }
        return false;
    }
}
