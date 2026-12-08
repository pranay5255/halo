// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ZephyrGateRaffle is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    uint256 private immutable fee;
    uint256 private immutable maxEntries;
    uint256 private count;
    bool private milestone;
    bool private claimed;
    address[] private entrants;
    mapping(address => bytes32) private commitments;
    mapping(address => bool) private isRevealed;
    mapping(address => bytes32) private secrets;

    constructor() {
        adminAccount = msg.sender;
        operatorAccount = msg.sender;
        fee = 0.1 ether;
        maxEntries = 100;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function entryFee() external view override returns (uint256) {
        return fee;
    }

    function cap() external view override returns (uint256) {
        return maxEntries;
    }

    function entryCount() external view override returns (uint256) {
        return count;
    }

    function prizePool() external view override returns (uint256) {
        return address(this).balance;
    }

    function milestoneMet() external view override returns (bool) {
        return milestone;
    }

    function commitmentOf(address entrant) external view override returns (bytes32) {
        return commitments[entrant];
    }

    function revealed(address entrant) external view override returns (bool) {
        return isRevealed[entrant];
    }

    function winner() external view override returns (address) {
        address best;
        bytes32 bestSecret;
        for (uint256 i = 0; i < entrants.length; i++) {
            address entrant = entrants[i];
            if (!isRevealed[entrant]) continue;
            bytes32 s = secrets[entrant];
            if (best == address(0) || uint256(s) > uint256(bestSecret)) {
                best = entrant;
                bestSecret = s;
            }
        }
        return best;
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorUpdated(account);
    }

    function contribute(bytes32 commitment) external payable override {
        if (msg.value != fee) revert EntryFeeMismatch();
        if (commitment == bytes32(0)) revert ZeroCommitment();
        if (commitments[msg.sender] != bytes32(0)) revert AlreadyEntered();
        if (count >= maxEntries) revert CapReached();
        commitments[msg.sender] = commitment;
        entrants.push(msg.sender);
        count += 1;
        emit EntryCommitted(msg.sender, commitment, count);
    }

    function reveal(bytes32 secret) external override {
        bytes32 stored = commitments[msg.sender];
        if (stored == bytes32(0)) revert NoCommitment();
        if (isRevealed[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encodePacked(secret, msg.sender)) != stored) revert BadReveal();
        isRevealed[msg.sender] = true;
        secrets[msg.sender] = secret;
        emit EntryRevealed(msg.sender, secret);
    }

    function recordMilestone(bytes32 milestoneId, bool met) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        milestone = met;
        emit MilestoneRecorded(milestoneId, met);
    }

    function claimPrize() external override {
        if (!milestone) revert MilestoneNotMet();
        address currentWinner = this.winner();
        if (currentWinner == address(0)) revert NoWinner();
        if (msg.sender != currentWinner) revert NotWinner();
        if (claimed) revert AlreadyClaimed();
        claimed = true;
        uint256 amount = address(this).balance;
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PrizeClaimed(msg.sender, amount);
    }
}
