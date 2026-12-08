// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HalcyonSnapshotTreasury is IContract {
    uint256 private immutable proposalDelay;
    uint256 private constant QUORUM = 100;
    uint256 private constant INITIAL_SUPPLY = 1_000_000;

    uint256 private shareTotal;
    uint256 private proposalCount;
    mapping(address => uint256) private shareBalances;
    mapping(address => uint256) private checkpointCount;
    mapping(address => mapping(uint256 => uint256)) private checkpointBlocks;
    mapping(address => mapping(uint256 => uint256)) private checkpointValues;

    struct Proposal {
        address proposer;
        address payable recipient;
        uint256 amount;
        uint256 snapshotBlock;
        uint256 executableAt;
        uint256 forVotes;
        uint256 againstVotes;
        bool executed;
        mapping(address => bool) voted;
    }
    mapping(uint256 => Proposal) private proposals;

    constructor(uint256 initialDelay) {
        if (initialDelay == 0) revert ZeroAmount();
        proposalDelay = initialDelay;
        _mint(msg.sender, INITIAL_SUPPLY);
    }

    function delay() external view override returns (uint256) {
        return proposalDelay;
    }

    function quorum() external view override returns (uint256) {
        return QUORUM;
    }

    function totalShares() external view override returns (uint256) {
        return shareTotal;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalances[account];
    }

    function treasuryBalance() external view override returns (uint256) {
        return address(this).balance;
    }

    function hasVoted(uint256 proposalId, address voter) external view override returns (bool) {
        return proposals[proposalId].voted[voter];
    }

    function getProposal(uint256 proposalId) external view override returns (address proposer, address recipient, uint256 amount, uint256 snapshotBlock, uint256 executableAt, uint256 forVotes, uint256 againstVotes, bool executed) {
        Proposal storage p = proposals[proposalId];
        return (p.proposer, p.recipient, p.amount, p.snapshotBlock, p.executableAt, p.forVotes, p.againstVotes, p.executed);
    }

    function transferShares(address to, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        _transferShares(msg.sender, to, amount);
        emit SharesTransferred(msg.sender, to, amount);
    }

    function fund() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Funded(msg.sender, msg.value);
    }

    function createProposal(address payable recipient, uint256 amount) external override returns (uint256 proposalId) {
        if (amount == 0) revert ZeroAmount();
        if (shareBalances[msg.sender] == 0) revert NoVotingPower();
        proposalId = proposalCount;
        proposalCount = proposalId + 1;
        Proposal storage p = proposals[proposalId];
        p.proposer = msg.sender;
        p.recipient = recipient;
        p.amount = amount;
        p.snapshotBlock = block.number;
        p.executableAt = block.timestamp + proposalDelay;
        emit ProposalCreated(proposalId, msg.sender, recipient, amount, p.snapshotBlock, p.executableAt);
    }

    function castVote(uint256 proposalId, bool support) external override {
        Proposal storage p = proposals[proposalId];
        if (p.proposer == address(0)) revert UnknownProposal();
        if (p.executed) revert AlreadyExecuted();
        if (p.voted[msg.sender]) revert AlreadyVoted();
        uint256 weight = _balanceAt(msg.sender, p.snapshotBlock);
        if (weight == 0) revert NoVotingPower();
        p.voted[msg.sender] = true;
        if (support) {
            p.forVotes += weight;
        } else {
            p.againstVotes += weight;
        }
        emit VoteCast(proposalId, msg.sender, support, weight);
    }

    function executeProposal(uint256 proposalId) external override {
        Proposal storage p = proposals[proposalId];
        if (p.proposer == address(0)) revert UnknownProposal();
        if (msg.sender != p.proposer) revert NotProposer();
        if (block.timestamp < p.executableAt) revert DelayNotElapsed();
        if (p.executed) revert AlreadyExecuted();
        if (p.forVotes <= p.againstVotes || p.forVotes < QUORUM) revert NotPassed();
        if (p.amount > address(this).balance) revert InsufficientFunds();
        p.executed = true;
        (bool ok, ) = p.recipient.call{value: p.amount}("");
        if (!ok) revert TransferFailed();
        emit ProposalExecuted(proposalId, p.recipient, p.amount);
    }

    function _mint(address account, uint256 amount) private {
        shareTotal += amount;
        uint256 newBalance = shareBalances[account] + amount;
        shareBalances[account] = newBalance;
        _writeCheckpoint(account, newBalance);
    }

    function _transferShares(address from, address to, uint256 amount) private {
        uint256 fromBalance = shareBalances[from];
        if (fromBalance < amount) revert InsufficientShares();
        uint256 newFrom = fromBalance - amount;
        uint256 newTo = shareBalances[to] + amount;
        shareBalances[from] = newFrom;
        shareBalances[to] = newTo;
        _writeCheckpoint(from, newFrom);
        _writeCheckpoint(to, newTo);
    }

    function _writeCheckpoint(address account, uint256 value) private {
        uint256 n = checkpointCount[account];
        if (n > 0 && checkpointBlocks[account][n - 1] == block.number) {
            checkpointValues[account][n - 1] = value;
        } else {
            checkpointBlocks[account][n] = block.number;
            checkpointValues[account][n] = value;
            checkpointCount[account] = n + 1;
        }
    }

    function _balanceAt(address account, uint256 blockNumber) private view returns (uint256) {
        uint256 n = checkpointCount[account];
        if (n == 0 || blockNumber < checkpointBlocks[account][0]) return 0;
        uint256 result = checkpointValues[account][0];
        for (uint256 i = 1; i < n; ++i) {
            if (checkpointBlocks[account][i] <= blockNumber) {
                result = checkpointValues[account][i];
            } else {
                break;
            }
        }
        return result;
    }
}
