// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BrambleGateRaffleSettlement is IContract {
    address private immutable ownerAccount;
    uint256 private immutable commitEnd;
    uint256 private immutable revealEnd;
    uint256 private constant delay = 1 hours;

    uint256 private pool;
    mapping(address => bytes32) private commitments;
    mapping(address => bool) private hasRevealed;
    address private pending;
    uint256 private requestedAt;

    constructor() {
        ownerAccount = msg.sender;
        commitEnd = block.timestamp + 1 days;
        revealEnd = block.timestamp + 2 days;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function commitDeadline() external view override returns (uint256) {
        return commitEnd;
    }

    function revealDeadline() external view override returns (uint256) {
        return revealEnd;
    }

    function settlementDelay() external view override returns (uint256) {
        return delay;
    }

    function prizePool() external view override returns (uint256) {
        return pool;
    }

    function commitmentOf(address entrant) external view override returns (bytes32) {
        return commitments[entrant];
    }

    function revealed(address entrant) external view override returns (bool) {
        return hasRevealed[entrant];
    }

    function pendingWinner() external view override returns (address) {
        return pending;
    }

    function settlementRequestedAt() external view override returns (uint256) {
        return requestedAt;
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        pool += msg.value;
        emit Funded(msg.sender, msg.value);
    }

    function commit(bytes32 commitment) external override {
        if (block.timestamp > commitEnd) revert CommitClosed();
        if (block.timestamp > revealEnd) revert CommitPhaseOpen();
        if (commitments[msg.sender] != bytes32(0)) revert AlreadyCommitted();
        commitments[msg.sender] = commitment;
        emit Committed(msg.sender, commitment);
    }

    function reveal(uint256 secret, bytes32 salt) external override {
        if (block.timestamp <= commitEnd) revert CommitPhaseOpen();
        if (block.timestamp > revealEnd) revert RevealClosed();
        if (commitments[msg.sender] == bytes32(0)) revert NoCommitment();
        if (hasRevealed[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encodePacked(secret, salt)) != commitments[msg.sender]) revert InvalidReveal();
        hasRevealed[msg.sender] = true;
        emit Revealed(msg.sender, secret);
    }

    function requestSettlement(address winner) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (block.timestamp <= revealEnd) revert RevealClosed();
        if (requestedAt != 0) revert SettlementPending();
        if (!hasRevealed[winner]) revert WinnerNotRevealed();
        if (pool == 0) revert NoPrizePool();
        pending = winner;
        requestedAt = block.timestamp;
        emit SettlementRequested(winner, requestedAt + delay);
    }

    function executeSettlement() external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (requestedAt == 0) revert SettlementNotRequested();
        if (block.timestamp < requestedAt + delay) revert TimelockNotElapsed();
        if (pool == 0) revert NoPrizePool();
        address winner = pending;
        uint256 amount = pool;
        (bool ok, ) = payable(winner).call{value: amount}("");
        if (!ok) revert TransferFailed();
        pending = address(0);
        requestedAt = 0;
        pool = 0;
        emit Settled(winner, amount);
    }
}
