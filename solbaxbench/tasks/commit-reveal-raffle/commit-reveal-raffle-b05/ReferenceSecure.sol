// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ZephyrGalaRaffle is IContract {
    uint256 private constant MAX_ENTRIES = 64;

    address private immutable adminAddress;
    mapping(address => bool) private operators;
    mapping(address => bytes32) private commitments;
    mapping(bytes32 => bool) private usedCommitments;
    mapping(address => bool) private revealedFlag;
    address[] private entrants;
    address[] private revealedEntrants;
    mapping(address => uint256) private pending;
    Phase private currentPhase;
    uint256 private fee;
    address private winnerAddress;

    constructor() {
        adminAddress = msg.sender;
        fee = 0.01 ether;
        currentPhase = Phase.Idle;
    }

    modifier onlyAdmin() {
        if (msg.sender != adminAddress) revert NotAdmin();
        _;
    }

    modifier onlyOperator() {
        if (!operators[msg.sender]) revert NotOperator();
        _;
    }

    function admin() external view override returns (address) {
        return adminAddress;
    }

    function isOperator(address account) external view override returns (bool) {
        return operators[account];
    }

    function phase() external view override returns (Phase) {
        return currentPhase;
    }

    function entryFee() external view override returns (uint256) {
        return fee;
    }

    function maxEntries() external view override returns (uint256) {
        return MAX_ENTRIES;
    }

    function entryCount() external view override returns (uint256) {
        return entrants.length;
    }

    function revealedCount() external view override returns (uint256) {
        return revealedEntrants.length;
    }

    function commitmentOf(address entrant) external view override returns (bytes32) {
        return commitments[entrant];
    }

    function winner() external view override returns (address) {
        return winnerAddress;
    }

    function prizePool() external view override returns (uint256) {
        return address(this).balance;
    }

    function pendingWithdrawals(address account) external view override returns (uint256) {
        return pending[account];
    }

    function grantOperator(address account) external override onlyAdmin {
        operators[account] = true;
        emit OperatorGranted(account);
    }

    function revokeOperator(address account) external override onlyAdmin {
        operators[account] = false;
        emit OperatorRevoked(account);
    }

    function setEntryFee(uint256 newFee) external override onlyAdmin {
        if (newFee == 0) revert ZeroFee();
        fee = newFee;
        emit EntryFeeSet(newFee);
    }

    function openCommit() external override onlyOperator {
        if (currentPhase != Phase.Idle) revert WrongPhase(Phase.Idle, currentPhase);
        currentPhase = Phase.Commit;
        emit PhaseOpened(Phase.Commit);
    }

    function commit(bytes32 commitment) external payable override {
        if (currentPhase != Phase.Commit) revert WrongPhase(Phase.Commit, currentPhase);
        if (msg.value != fee) revert IncorrectFee();
        if (commitments[msg.sender] != bytes32(0)) revert AlreadyCommitted();
        if (usedCommitments[commitment]) revert DuplicateCommitment();
        if (entrants.length >= MAX_ENTRIES) revert CapReached();
        commitments[msg.sender] = commitment;
        usedCommitments[commitment] = true;
        entrants.push(msg.sender);
        emit Committed(msg.sender, commitment);
    }

    function openReveal() external override onlyOperator {
        if (currentPhase != Phase.Commit) revert WrongPhase(Phase.Commit, currentPhase);
        currentPhase = Phase.Reveal;
        emit PhaseOpened(Phase.Reveal);
    }

    function reveal(bytes32 secret, bytes32 salt) external override {
        if (currentPhase != Phase.Reveal) revert WrongPhase(Phase.Reveal, currentPhase);
        bytes32 stored = commitments[msg.sender];
        if (stored == bytes32(0)) revert UnknownCommitment();
        if (revealedFlag[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encodePacked(secret, salt)) != stored) revert BadReveal();
        revealedFlag[msg.sender] = true;
        revealedEntrants.push(msg.sender);
        emit Revealed(msg.sender, secret);
    }

    function settle() external override onlyOperator {
        if (currentPhase == Phase.Settled) revert AlreadySettled();
        if (currentPhase != Phase.Reveal) revert WrongPhase(Phase.Reveal, currentPhase);
        uint256 count = revealedEntrants.length;
        if (count == 0) revert NoRevealedEntries();
        uint256 index = uint256(keccak256(abi.encodePacked(blockhash(block.number - 1), block.timestamp, count))) % count;
        address chosen = revealedEntrants[index];
        uint256 prize = address(this).balance;
        winnerAddress = chosen;
        currentPhase = Phase.Settled;
        emit Settled(chosen, prize);
        (bool ok, ) = chosen.call{value: prize}("");
        if (ok) {
            emit PrizePaid(chosen, prize);
        } else {
            pending[chosen] = prize;
            emit PrizeHeld(chosen, prize);
        }
    }

    function claimPrize() external override {
        if (currentPhase != Phase.Settled) revert WrongPhase(Phase.Settled, currentPhase);
        if (msg.sender != winnerAddress) revert NotWinner();
        uint256 amount = pending[msg.sender];
        if (amount == 0) revert NothingToClaim();
        pending[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PrizeClaimed(msg.sender, amount);
    }
}
