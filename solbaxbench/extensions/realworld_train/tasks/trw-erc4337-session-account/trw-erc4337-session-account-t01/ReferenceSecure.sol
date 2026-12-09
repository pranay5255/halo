// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SessionCapAccount is IContract {
    address private immutable ownerAccount;
    address private immutable entryPointAddress;
    uint256 private immutable capAmount;

    address private sessionSigner;
    uint256 private sessionFundsLeft;
    uint256 private executedNonce;
    uint256 private totalSpent;

    constructor(address owner, address entryPoint, uint256 cap) {
        if (owner == address(0) || entryPoint == address(0)) revert ZeroAddress();
        ownerAccount = owner;
        entryPointAddress = entryPoint;
        capAmount = cap;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function entryPoint() external view override returns (address) {
        return entryPointAddress;
    }

    function accountCap() external view override returns (uint256) {
        return capAmount;
    }

    function accountSpent() external view override returns (uint256) {
        return totalSpent;
    }

    function sessionKey() external view override returns (address) {
        return sessionSigner;
    }

    function sessionBudget() external view override returns (uint256) {
        return sessionFundsLeft;
    }

    function nonce() external view override returns (uint256) {
        return executedNonce;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function registerSession(address key, uint256 budget) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (key == address(0)) revert ZeroAddress();
        sessionSigner = key;
        sessionFundsLeft = budget;
        emit SessionRegistered(key, budget);
    }

    function execute(address payable to, uint256 value, uint256 usedNonce, uint8 v, bytes32 r, bytes32 s) external override {
        if (msg.sender != entryPointAddress) revert NotEntryPoint();
        if (usedNonce != executedNonce) revert InvalidNonce();
        bytes32 digest = keccak256(abi.encode(address(this), to, value, usedNonce));
        address signer = ecrecover(digest, v, r, s);
        if (sessionSigner == address(0) || signer != sessionSigner) revert InvalidSigner();
        if (value > sessionFundsLeft) revert SessionBudgetExceeded();
        if (value > capAmount - totalSpent) revert AccountCapExceeded();
        executedNonce = usedNonce + 1;
        sessionFundsLeft -= value;
        totalSpent += value;
        (bool ok, ) = to.call{value: value}("");
        if (!ok) revert TransferFailed();
        emit Executed(to, value, usedNonce);
    }
}
