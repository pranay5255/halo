// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IGovernanceToken} from "./IContract.sol";

contract TulipCouncilTreasury is IContract {
    struct Proposal {
        address proposer;
        address recipient;
        uint256 amount;
        uint256 startBlock;
        uint256 endBlock;
        uint256 snapshotBlock;
        uint256 forVotes;
        uint256 againstVotes;
        bool executed;
        mapping(address => bool) voted;
    }

    address private immutable ownerAccount;
    IGovernanceToken private immutable token;
    IERC20 private immutable treasuryAsset;
    uint256 private quorum;
    uint256 private count;
    mapping(uint256 => Proposal) private proposals;

    constructor(address token_, address asset_, uint256 quorumBps_) {
        if (token_ == address(0) || asset_ == address(0)) revert InvalidRecipient();
        if (quorumBps_ > 10000) revert QuorumOutOfRange();
        ownerAccount = msg.sender;
        token = IGovernanceToken(token_);
        treasuryAsset = IERC20(asset_);
        quorum = quorumBps_;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function governanceToken() external view override returns (IGovernanceToken) {
        return token;
    }

    function asset() external view override returns (IERC20) {
        return treasuryAsset;
    }

    function quorumBps() external view override returns (uint256) {
        return quorum;
    }

    function proposalCount() external view override returns (uint256) {
        return count;
    }

    function getProposal(uint256 id) external view override returns (address proposer, address recipient, uint256 amount, uint256 startBlock, uint256 endBlock, uint256 snapshotBlock, uint256 forVotes, uint256 againstVotes, bool executed) {
        if (id == 0 || id > count) revert ProposalNotFound();
        Proposal storage p = proposals[id];
        return (p.proposer, p.recipient, p.amount, p.startBlock, p.endBlock, p.snapshotBlock, p.forVotes, p.againstVotes, p.executed);
    }

    function hasVoted(uint256 id, address voter) external view override returns (bool) {
        if (id == 0 || id > count) revert ProposalNotFound();
        return proposals[id].voted[voter];
    }

    function fund(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!treasuryAsset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Funded(msg.sender, amount);
    }

    function setQuorumBps(uint256 bps) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (bps > 10000) revert QuorumOutOfRange();
        quorum = bps;
        emit QuorumUpdated(bps);
    }

    function propose(address recipient, uint256 amount, uint256 votingPeriod) external override returns (uint256 id) {
        if (recipient == address(0)) revert InvalidRecipient();
        if (amount == 0) revert ZeroAmount();
        if (votingPeriod == 0) revert InvalidPeriod();
        count += 1;
        id = count;
        Proposal storage p = proposals[id];
        p.proposer = msg.sender;
        p.recipient = recipient;
        p.amount = amount;
        p.startBlock = block.number;
        p.endBlock = block.number + votingPeriod;
        p.snapshotBlock = block.number;
        emit Proposed(id, msg.sender, recipient, amount, p.startBlock, p.endBlock, p.snapshotBlock);
    }

    function castVote(uint256 id, bool support) external override {
        if (id == 0 || id > count) revert ProposalNotFound();
        Proposal storage p = proposals[id];
        if (block.number < p.startBlock || block.number > p.endBlock) revert VotingNotActive();
        if (p.voted[msg.sender]) revert AlreadyVoted();
        uint256 power = token.balanceOfAt(msg.sender, p.snapshotBlock);
        if (power == 0) revert NoVotingPower();
        p.voted[msg.sender] = true;
        if (support) {
            p.forVotes += power;
        } else {
            p.againstVotes += power;
        }
        emit Voted(id, msg.sender, support, power);
    }

    function execute(uint256 id) external override {
        if (id == 0 || id > count) revert ProposalNotFound();
        Proposal storage p = proposals[id];
        if (block.number <= p.endBlock) revert ProposalNotEnded();
        if (p.executed) revert AlreadyExecuted();
        uint256 supply = token.totalSupplyAt(p.snapshotBlock);
        if (!(p.forVotes > p.againstVotes && p.forVotes * 10000 >= quorum * supply)) revert ProposalFailed();
        p.executed = true;
        if (treasuryAsset.balanceOf(address(this)) < p.amount) revert InsufficientTreasury();
        if (!treasuryAsset.transfer(p.recipient, p.amount)) revert TransferFailed();
        emit Executed(id, p.recipient, p.amount);
    }
}
