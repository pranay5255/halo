// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract FernSessionAccount is IContract {
    struct SessionKey {
        uint256 spendLimit;
        uint256 spent;
        uint64 expiry;
        bool revoked;
        uint64 nonce;
        bool exists;
    }

    struct Request {
        address key;
        address target;
        uint256 value;
        bool active;
    }

    address private immutable ownerAccount;
    address private immutable entryPointAddress;
    mapping(address => SessionKey) private keys;
    mapping(uint256 => Request) private requests;
    uint256 private requestTotal;

    constructor(address owner_, address entryPoint_) {
        ownerAccount = owner_;
        entryPointAddress = entryPoint_;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function entryPoint() external view override returns (address) {
        return entryPointAddress;
    }

    function requestCount() external view override returns (uint256) {
        return requestTotal;
    }

    function keyInfo(address key) external view override returns (uint256, uint256, uint64, bool, uint64) {
        SessionKey storage k = keys[key];
        return (k.spendLimit, k.spent, k.expiry, k.revoked, k.nonce);
    }

    function pendingRequest(uint256 requestId) external view override returns (address, address, uint256, bool) {
        Request storage r = requests[requestId];
        return (r.key, r.target, r.value, r.active);
    }

    function scheduleDigest(address key, address target, uint256 value) public view override returns (bytes32) {
        return keccak256(abi.encode(address(this), block.chainid, key, keys[key].nonce, target, value));
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroValue();
        emit Funded(msg.sender, msg.value);
    }

    function registerSessionKey(address key, uint256 spendLimit, uint64 expiry) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (spendLimit == 0) revert ZeroLimit();
        if (keys[key].exists) revert KeyAlreadyRegistered();
        keys[key] = SessionKey({
            spendLimit: spendLimit,
            spent: 0,
            expiry: expiry,
            revoked: false,
            nonce: 0,
            exists: true
        });
        emit SessionKeyRegistered(key, spendLimit, expiry);
    }

    function revokeSessionKey(address key) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (!keys[key].exists) revert KeyNotRegistered();
        keys[key].revoked = true;
        emit SessionKeyRevoked(key);
    }

    function scheduleCall(address key, address target, uint256 value, uint8 v, bytes32 r, bytes32 s)
        external
        override
        returns (uint256)
    {
        if (value == 0) revert ZeroValue();
        SessionKey storage k = keys[key];
        if (!k.exists) revert KeyNotRegistered();
        if (k.revoked) revert KeyRevoked();
        if (block.timestamp > k.expiry) revert KeyExpired();
        bytes32 digest = scheduleDigest(key, target, value);
        if (ecrecover(digest, v, r, s) != key) revert InvalidSignature();
        k.nonce += 1;
        requestTotal += 1;
        requests[requestTotal] = Request({key: key, target: target, value: value, active: true});
        emit CallScheduled(requestTotal, key, target, value);
        return requestTotal;
    }

    function cancelCall(uint256 requestId) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (!requests[requestId].active) revert RequestNotActive();
        requests[requestId].active = false;
        emit CallCancelled(requestId);
    }

    function executeCall(uint256 requestId) external override {
        if (msg.sender != entryPointAddress) revert NotEntryPoint();
        Request storage r = requests[requestId];
        if (!r.active) revert RequestNotActive();
        SessionKey storage k = keys[r.key];
        if (k.revoked) revert KeyRevoked();
        if (block.timestamp > k.expiry) revert KeyExpired();
        if (k.spent + r.value > k.spendLimit) revert SpendLimitExceeded();
        if (address(this).balance < r.value) revert InsufficientBalance();
        k.spent += r.value;
        r.active = false;
        (bool ok, ) = r.target.call{value: r.value}("");
        if (!ok) revert TransferFailed();
        emit CallExecuted(requestId, r.key, r.target, r.value);
    }
}
