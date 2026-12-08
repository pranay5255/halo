// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error ZeroAmount();
    error CommitPhaseOpen();
    error CommitClosed();
    error RevealClosed();
    error AlreadyCommitted();
    error NoCommitment();
    error AlreadyRevealed();
    error InvalidReveal();
    error WinnerNotRevealed();
    error NoPrizePool();
    error SettlementPending();
    error SettlementNotRequested();
    error TimelockNotElapsed();
    error TransferFailed();

    event Funded(address indexed from, uint256 amount);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, uint256 secret);
    event SettlementRequested(address indexed winner, uint256 readyAt);
    event Settled(address indexed winner, uint256 amount);

    function owner() external view returns (address);
    function commitDeadline() external view returns (uint256);
    function revealDeadline() external view returns (uint256);
    function settlementDelay() external view returns (uint256);
    function prizePool() external view returns (uint256);
    function commitmentOf(address entrant) external view returns (bytes32);
    function revealed(address entrant) external view returns (bool);
    function pendingWinner() external view returns (address);
    function settlementRequestedAt() external view returns (uint256);
    function fund() external payable;
    function commit(bytes32 commitment) external;
    function reveal(uint256 secret, bytes32 salt) external;
    function requestSettlement(address winner) external;
    function executeSettlement() external;
}
