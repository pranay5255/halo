// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOrganizer();
    error RoundStillActive();
    error BadSchedule();
    error NoActiveRound();
    error CommitWindowClosed();
    error RevealWindowInactive();
    error RevealWindowStillOpen();
    error EmptyBatch();
    error WrongValue();
    error LengthMismatch();
    error NotEntryOwner();
    error EntryAlreadyRevealed();
    error CommitmentMismatch();
    error RoundAlreadySettled();
    error TransferFailed();

    event RoundOpened(uint256 indexed roundId, uint256 entryFee, uint64 commitDeadline, uint64 revealDeadline);
    event EntryCommitted(uint256 indexed roundId, uint256 indexed entryId, address indexed account, bytes32 commitment);
    event EntryRevealed(uint256 indexed roundId, uint256 indexed entryId, address indexed account, bytes32 secret);
    event RoundSettled(uint256 indexed roundId, address indexed winner, uint256 prize, uint256 revealedCount, bytes32 finalSeed);

    function openRound(uint256 entryFee, uint64 commitDeadline, uint64 revealDeadline) external;
    function batchEnter(bytes32[] calldata commitments) external payable;
    function batchReveal(uint256[] calldata entryIds, bytes32[] calldata secrets) external;
    function settleRound() external;

    function organizer() external view returns (address);
    function currentRoundId() external view returns (uint256);
    function getRound(uint256 roundId)
        external
        view
        returns (
            uint256 entryFee,
            uint64 commitDeadline,
            uint64 revealDeadline,
            uint256 pot,
            bool active,
            bool settled,
            address winner,
            uint256 revealedCount,
            bytes32 seed
        );
    function getEntry(uint256 entryId)
        external
        view
        returns (uint256 roundId, address owner, bytes32 commitment, bool revealed);
    function totalEntries(uint256 roundId) external view returns (uint256);
}
