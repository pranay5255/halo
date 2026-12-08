// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BrambleCometRaffle is IContract {
    uint256 private constant CAP = 1 ether;

    address private immutable organizerAccount;
    Phase private currentPhase;
    uint256 private totalPot;

    mapping(address => uint256) private contributedAmount;
    mapping(address => bytes32) private commitments;
    mapping(address => bool) private revealedFlag;
    address[] private revealedList;

    constructor() {
        organizerAccount = msg.sender;
        currentPhase = Phase.Commit;
    }

    function organizer() external view override returns (address) {
        return organizerAccount;
    }

    function phase() external view override returns (Phase) {
        return currentPhase;
    }

    function pot() external view override returns (uint256) {
        return totalPot;
    }

    function entryCap() external view override returns (uint256) {
        return CAP;
    }

    function contributed(address account) external view override returns (uint256) {
        return contributedAmount[account];
    }

    function commitmentOf(address account) external view override returns (bytes32) {
        return commitments[account];
    }

    function hasRevealed(address account) external view override returns (bool) {
        return revealedFlag[account];
    }

    function commit(bytes32 commitment) external payable override {
        if (currentPhase != Phase.Commit) revert WrongPhase();
        if (msg.value == 0) revert ZeroContribution();
        if (contributedAmount[msg.sender] + msg.value > CAP) revert ContributionCapExceeded();
        commitments[msg.sender] = commitment;
        contributedAmount[msg.sender] += msg.value;
        totalPot += msg.value;
        emit Committed(msg.sender, commitment, msg.value);
    }

    function startReveal() external override {
        if (msg.sender != organizerAccount) revert NotOrganizer();
        if (currentPhase != Phase.Commit) revert WrongPhase();
        currentPhase = Phase.Reveal;
        emit PhaseChanged(Phase.Reveal);
    }

    function reveal(uint256 secret) external override {
        if (currentPhase != Phase.Reveal) revert WrongPhase();
        bytes32 stored = commitments[msg.sender];
        if (stored == bytes32(0)) revert NoCommitment();
        if (revealedFlag[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encodePacked(secret, msg.sender)) != stored) revert InvalidReveal();
        revealedFlag[msg.sender] = true;
        revealedList.push(msg.sender);
        emit Revealed(msg.sender, secret);
    }

    function settle() external override {
        if (msg.sender != organizerAccount) revert NotOrganizer();
        if (currentPhase != Phase.Reveal) revert WrongPhase();
        if (revealedList.length == 0) revert NoEligibleEntries();
        uint256 index = uint256(keccak256(abi.encodePacked(blockhash(block.number - 1), revealedList.length))) % revealedList.length;
        address winner = revealedList[index];
        uint256 prize = totalPot;
        totalPot = 0;
        currentPhase = Phase.Settled;
        (bool ok, ) = winner.call{value: prize}("");
        if (!ok) revert TransferFailed();
        emit Settled(winner, prize);
    }
}
