// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SolsticeRareMintDesk is IContract {
    struct Request {
        address minter;
        bytes32 commitment;
        bool executed;
    }

    mapping(uint256 => Request) private requests;
    mapping(uint256 => uint8) private tiers;
    uint256 private nextId;

    constructor() {
        nextId = 1;
    }

    function requestMint(bytes32 commitment) external override returns (uint256 requestId) {
        if (commitment == bytes32(0)) revert ZeroCommitment();
        requestId = nextId;
        nextId += 1;
        requests[requestId] = Request({minter: msg.sender, commitment: commitment, executed: false});
        emit MintRequested(requestId, msg.sender, commitment);
    }

    function executeMint(uint256 requestId, uint256 salt) external override returns (uint8 tier) {
        Request storage r = requests[requestId];
        if (r.minter == address(0)) revert RequestNotFound();
        if (r.executed) revert RequestAlreadyExecuted();
        if (r.minter != msg.sender) revert NotRequestOwner();
        if (keccak256(abi.encodePacked(msg.sender, salt)) != r.commitment) revert CommitmentMismatch();
        r.executed = true;
        tier = uint8(uint256(block.timestamp) % 4);
        tiers[requestId] = tier;
        emit MintExecuted(requestId, msg.sender, tier);
    }

    function previewTier(uint256 requestId, uint256 salt) external view override returns (uint8 tier) {
        Request storage r = requests[requestId];
        if (r.minter == address(0)) revert RequestNotFound();
        if (r.executed) revert RequestAlreadyExecuted();
        if (keccak256(abi.encodePacked(msg.sender, salt)) != r.commitment) revert CommitmentMismatch();
        tier = uint8(uint256(block.timestamp) % 4);
    }

    function pendingCommitment(uint256 requestId) external view override returns (bytes32) {
        Request storage r = requests[requestId];
        if (r.minter == address(0)) revert RequestNotFound();
        return r.commitment;
    }

    function isExecuted(uint256 requestId) external view override returns (bool) {
        Request storage r = requests[requestId];
        if (r.minter == address(0)) revert RequestNotFound();
        return r.executed;
    }

    function mintedTier(uint256 requestId) external view override returns (uint8) {
        Request storage r = requests[requestId];
        if (r.minter == address(0)) revert RequestNotFound();
        if (!r.executed) revert RequestAlreadyExecuted();
        return tiers[requestId];
    }

    function nextRequestId() external view override returns (uint256) {
        return nextId;
    }
}
