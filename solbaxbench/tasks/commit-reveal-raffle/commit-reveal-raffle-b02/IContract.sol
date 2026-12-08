// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotStarted();
    error AlreadyStarted();
    error ZeroCommitment();
    error WrongTicketPrice();
    error CommitPhaseClosed();
    error DuplicateCommitment();
    error RevealTooEarly();
    error RevealPhaseClosed();
    error NoCommitment();
    error AlreadyRevealed();
    error BadReveal();
    error RevealPhaseOpen();
    error AlreadyRequested();
    error NotRequested();
    error AlreadyExecuted();
    error NoRevealedEntries();
    error PrizeTransferFailed();

    event RaffleStarted(uint256 ticketPrice, uint256 commitDeadline, uint256 revealDeadline);
    event Committed(address indexed entrant, bytes32 commitment);
    event Revealed(address indexed entrant, bytes32 secret);
    event SettlementRequested(address indexed requester, uint256 requestedAt);
    event PrizePaid(address indexed winner, uint256 amount);
    event PrizeUnclaimed(address indexed winner, uint256 amount);
    event SettlementExecuted(address indexed winner, uint256 amount, uint256 revealedCount);

    function startRaffle(uint256 ticketPrice, uint256 commitDuration, uint256 revealDuration) external;
    function commit(bytes32 commitment) external payable;
    function reveal(bytes32 secret) external;
    function requestSettlement() external;
    function executeSettlement() external;
    function started() external view returns (bool);
    function ticketPrice() external view returns (uint256);
    function commitDeadline() external view returns (uint256);
    function revealDeadline() external view returns (uint256);
    function entrantCount() external view returns (uint256);
    function commitmentOf(address entrant) external view returns (bytes32);
    function isRevealed(address entrant) external view returns (bool);
    function settlementRequested() external view returns (bool);
    function executed() external view returns (bool);
}
