// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MyrtleProofDistributor is IContract {
    struct Record {
        address account;
        uint128 amount;
        bool requested;
        bool executed;
    }

    address private immutable asset;
    bytes32 private immutable commitment;
    uint256 private immutable limit;
    uint256 private total;
    mapping(uint256 => Record) private records;

    constructor(address token_, bytes32 root_, uint256 limit_) {
        if (token_ == address(0) || root_ == bytes32(0) || limit_ == 0) revert InvalidSetup();
        asset = token_;
        commitment = root_;
        limit = limit_;
    }

    function request(uint256 index, uint256 amount, bytes32[] calldata proof) external override {
        if (amount == 0 || amount > type(uint128).max) revert InvalidAmount();
        if (records[index].requested) revert AlreadyRequested();
        bytes32 hash = keccak256(abi.encode(index, msg.sender, amount));
        for (uint256 i = 0; i < proof.length; i++) {
            bytes32 sibling = proof[i];
            hash = hash < sibling ? keccak256(abi.encodePacked(hash, sibling)) : keccak256(abi.encodePacked(sibling, hash));
        }
        if (hash != commitment) revert InvalidProof();
        if (amount > limit - total) revert AllocationExceeded();
        total += amount;
        records[index] = Record(msg.sender, uint128(amount), true, false);
        emit Requested(index, msg.sender, amount);
    }

    function execute(uint256 index) external override {
        Record storage record = records[index];
        if (!record.requested || record.executed) revert NotPending();
        record.executed = true;
        if (!IERC20(asset).transfer(record.account, record.amount)) revert TransferFailed();
        emit Executed(index, record.account, record.amount);
    }

    function requestInfo(uint256 index) external view override returns (address account, uint128 amount, bool requested, bool executed) {
        Record storage record = records[index];
        return (record.account, record.amount, record.requested, record.executed);
    }

    function requestedTotal() external view override returns (uint256) { return total; }
    function token() external view override returns (address) { return asset; }
    function root() external view override returns (bytes32) { return commitment; }
    function allocationLimit() external view override returns (uint256) { return limit; }
}
