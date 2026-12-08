// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IGovernanceToken {
    function balanceOf(address account) external view returns (uint256);
    function balanceOfAt(address account, uint256 blockNumber) external view returns (uint256);
    function totalSupply() external view returns (uint256);
    function totalSupplyAt(uint256 blockNumber) external view returns (uint256);
}

interface IContract {
    error NotOwner();
    error QuorumOutOfRange();
    error ZeroAmount();
    error InvalidRecipient();
    error InvalidPeriod();
    error ProposalNotFound();
    error VotingNotActive();
    error AlreadyVoted();
    error NoVotingPower();
    error ProposalNotEnded();
    error ProposalFailed();
    error AlreadyExecuted();
    error InsufficientTreasury();
    error TransferFailed();

    event Funded(address indexed from, uint256 amount);
    event QuorumUpdated(uint256 bps);
    event Proposed(uint256 indexed id, address indexed proposer, address indexed recipient, uint256 amount, uint256 startBlock, uint256 endBlock, uint256 snapshotBlock);
    event Voted(uint256 indexed id, address indexed voter, bool support, uint256 power);
    event Executed(uint256 indexed id, address indexed recipient, uint256 amount);

    function owner() external view returns (address);
    function governanceToken() external view returns (IGovernanceToken);
    function asset() external view returns (IERC20);
    function quorumBps() external view returns (uint256);
    function proposalCount() external view returns (uint256);
    function getProposal(uint256 id) external view returns (address proposer, address recipient, uint256 amount, uint256 startBlock, uint256 endBlock, uint256 snapshotBlock, uint256 forVotes, uint256 againstVotes, bool executed);
    function hasVoted(uint256 id, address voter) external view returns (bool);
    function fund(uint256 amount) external;
    function setQuorumBps(uint256 bps) external;
    function propose(address recipient, uint256 amount, uint256 votingPeriod) external returns (uint256 id);
    function castVote(uint256 id, bool support) external;
    function execute(uint256 id) external;
}
