// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error InsufficientShares();
    error NoVotingPower();
    error UnknownProposal();
    error AlreadyVoted();
    error AlreadyExecuted();
    error NotProposer();
    error DelayNotElapsed();
    error NotPassed();
    error InsufficientFunds();
    error TransferFailed();

    event SharesTransferred(address indexed from, address indexed to, uint256 amount);
    event Funded(address indexed from, uint256 amount);
    event ProposalCreated(uint256 indexed proposalId, address indexed proposer, address indexed recipient, uint256 amount, uint256 snapshotBlock, uint256 executableAt);
    event VoteCast(uint256 indexed proposalId, address indexed voter, bool support, uint256 weight);
    event ProposalExecuted(uint256 indexed proposalId, address indexed recipient, uint256 amount);

    function delay() external view returns (uint256);
    function quorum() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function treasuryBalance() external view returns (uint256);
    function hasVoted(uint256 proposalId, address voter) external view returns (bool);
    function getProposal(uint256 proposalId) external view returns (address proposer, address recipient, uint256 amount, uint256 snapshotBlock, uint256 executableAt, uint256 forVotes, uint256 againstVotes, bool executed);
    function transferShares(address to, uint256 amount) external;
    function fund() external payable;
    function createProposal(address payable recipient, uint256 amount) external returns (uint256 proposalId);
    function castVote(uint256 proposalId, bool support) external;
    function executeProposal(uint256 proposalId) external;
}
