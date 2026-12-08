// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    enum Phase { Commit, Reveal, Settled }

    error NotOrganizer();
    error WrongPhase();
    error ZeroContribution();
    error ContributionCapExceeded();
    error NoCommitment();
    error AlreadyRevealed();
    error InvalidReveal();
    error NoEligibleEntries();
    error TransferFailed();

    event Committed(address indexed participant, bytes32 commitment, uint256 amount);
    event PhaseChanged(Phase newPhase);
    event Revealed(address indexed participant, uint256 secret);
    event Settled(address indexed winner, uint256 prize);

    function organizer() external view returns (address);
    function phase() external view returns (Phase);
    function pot() external view returns (uint256);
    function entryCap() external view returns (uint256);
    function contributed(address account) external view returns (uint256);
    function commitmentOf(address account) external view returns (bytes32);
    function hasRevealed(address account) external view returns (bool);
    function commit(bytes32 commitment) external payable;
    function startReveal() external;
    function reveal(uint256 secret) external;
    function settle() external;
}
