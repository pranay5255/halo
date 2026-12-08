// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotOperator();
    error EntryFeeMismatch();
    error ZeroCommitment();
    error AlreadyEntered();
    error CapReached();
    error NoCommitment();
    error AlreadyRevealed();
    error BadReveal();
    error MilestoneNotMet();
    error NoWinner();
    error NotWinner();
    error AlreadyClaimed();
    error TransferFailed();

    event OperatorUpdated(address indexed account);
    event EntryCommitted(address indexed entrant, bytes32 commitment, uint256 index);
    event EntryRevealed(address indexed entrant, bytes32 secret);
    event MilestoneRecorded(bytes32 indexed milestoneId, bool met);
    event PrizeClaimed(address indexed winner, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function entryFee() external view returns (uint256);
    function cap() external view returns (uint256);
    function entryCount() external view returns (uint256);
    function prizePool() external view returns (uint256);
    function milestoneMet() external view returns (bool);
    function commitmentOf(address entrant) external view returns (bytes32);
    function revealed(address entrant) external view returns (bool);
    function winner() external view returns (address);
    function setOperator(address account) external;
    function contribute(bytes32 commitment) external payable;
    function reveal(bytes32 secret) external;
    function recordMilestone(bytes32 milestoneId, bool met) external;
    function claimPrize() external;
}
