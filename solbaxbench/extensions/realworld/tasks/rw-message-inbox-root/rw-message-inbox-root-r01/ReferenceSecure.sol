// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SorrelRootInbox is IContract {
    bytes32 private _root;
    address private _updater;
    uint256 private _capPerAccount;
    bool private _initialized;
    uint256 private _messageCount;
    mapping(address => uint256) private _contributed;

    constructor(bytes32 root_, address updater_, uint256 capPerAccount_) {
        if (root_ == bytes32(0)) revert ZeroRoot();
        _root = root_;
        _updater = updater_;
        _capPerAccount = capPerAccount_;
        _initialized = true;
        emit Initialized(root_, updater_);
    }

    function initialize(bytes32 root_, address updater_) external override {
        if (_initialized) revert AlreadyInitialized();
        if (root_ == bytes32(0)) revert ZeroRoot();
        _initialized = true;
        _root = root_;
        _updater = updater_;
        emit Initialized(root_, updater_);
    }

    function updateRoot(bytes32 newRoot) external override {
        if (msg.sender != _updater) revert NotUpdater();
        if (newRoot == bytes32(0)) revert ZeroRoot();
        bytes32 old = _root;
        _root = newRoot;
        emit RootUpdated(old, newRoot);
    }

    function submit(bytes32[] calldata proof, address recipient, uint256 amount) external override returns (uint256 messageId) {
        if (amount == 0) revert ZeroAmount();
        if (_contributed[msg.sender] + amount > _capPerAccount) revert CapExceeded();
        if (!_verify(proof, recipient, amount)) revert InvalidProof();
        _contributed[msg.sender] += amount;
        messageId = _messageCount;
        _messageCount += 1;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit MessageDispatched(messageId, msg.sender, recipient, amount);
    }

    function root() external view override returns (bytes32) {
        return _root;
    }

    function updater() external view override returns (address) {
        return _updater;
    }

    function capPerAccount() external view override returns (uint256) {
        return _capPerAccount;
    }

    function contributed(address account) external view override returns (uint256) {
        return _contributed[account];
    }

    function messageCount() external view override returns (uint256) {
        return _messageCount;
    }

    function _verify(bytes32[] calldata proof, address recipient, uint256 amount) private view returns (bool) {
        bytes32 computed = keccak256(abi.encode(recipient, amount));
        for (uint256 i = 0; i < proof.length; ++i) {
            bytes32 node = proof[i];
            if (computed < node) {
                computed = keccak256(abi.encodePacked(computed, node));
            } else {
                computed = keccak256(abi.encodePacked(node, computed));
            }
        }
        return computed == _root;
    }
}
