// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract YarrowRootInbox is IContract {
    uint256 private constant DELAY = 1 days;

    address private owner;
    bool private initialized;
    bytes32 private currentRoot;
    address private rootUpdater;
    bytes32 private nextRoot;
    uint256 private nextEta;
    mapping(bytes32 => bool) private claimed;

    constructor() {
        owner = msg.sender;
    }

    function initialize(bytes32 root_, address updater_) external override {
        if (initialized) revert AlreadyInitialized();
        if (msg.sender != owner) revert Unauthorized();
        if (root_ == bytes32(0)) revert ZeroRoot();
        if (updater_ == address(0)) revert ZeroUpdater();
        initialized = true;
        currentRoot = root_;
        rootUpdater = updater_;
        emit Initialized(root_, updater_);
    }

    function requestRootUpdate(bytes32 newRoot) external override {
        if (msg.sender != rootUpdater) revert NotUpdater();
        if (newRoot == bytes32(0)) revert ZeroRoot();
        nextRoot = newRoot;
        nextEta = block.timestamp + DELAY;
        emit RootUpdateRequested(newRoot, nextEta);
    }

    function executeRootUpdate() external override {
        if (nextRoot == bytes32(0)) revert NoPendingUpdate();
        if (block.timestamp < nextEta) revert DelayNotElapsed();
        bytes32 newRoot = nextRoot;
        currentRoot = newRoot;
        nextRoot = bytes32(0);
        nextEta = 0;
        emit RootActivated(newRoot);
    }

    function submitMessage(bytes32 leaf, bytes32[] calldata proof, address recipient, uint256 amount) external payable override {
        if (amount == 0) revert ZeroAmount();
        if (msg.value != amount) revert ValueMismatch();
        if (claimed[leaf]) revert LeafAlreadyClaimed();
        if (!_verify(leaf, proof)) revert InvalidProof();
        claimed[leaf] = true;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit MessageDispatched(leaf, recipient, amount);
    }

    function root() external view override returns (bytes32) {
        return currentRoot;
    }

    function updater() external view override returns (address) {
        return rootUpdater;
    }

    function pendingRoot() external view override returns (bytes32) {
        return nextRoot;
    }

    function pendingEta() external view override returns (uint256) {
        return nextEta;
    }

    function isClaimed(bytes32 leaf) external view override returns (bool) {
        return claimed[leaf];
    }

    function delay() external view override returns (uint256) {
        return DELAY;
    }

    function _verify(bytes32 leaf, bytes32[] calldata proof) private view returns (bool) {
        bytes32 h = leaf;
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 p = proof[i];
            if (h < p) {
                h = keccak256(abi.encodePacked(h, p));
            } else {
                h = keccak256(abi.encodePacked(p, h));
            }
        }
        return h == currentRoot;
    }
}
