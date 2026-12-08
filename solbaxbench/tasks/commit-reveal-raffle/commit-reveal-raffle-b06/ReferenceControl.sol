// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CloverBatchRaffle is IContract {
    struct Round {
        uint256 entryFee;
        uint64 commitDeadline;
        uint64 revealDeadline;
        uint256 pot;
        bool active;
        bool settled;
        address winner;
        bytes32 seed;
        uint256 entryCount;
        uint256[] revealedEntryIds;
    }

    struct Entry {
        uint256 roundId;
        address owner;
        bytes32 commitment;
        bool revealed;
    }

    address private immutable _organizer;
    uint256 private _currentRoundId;
    uint256 private _nextEntryId = 1;
    mapping(uint256 => Round) private _rounds;
    mapping(uint256 => Entry) private _entries;

    constructor() {
        _organizer = msg.sender;
    }

    function openRound(uint256 entryFee, uint64 commitDeadline, uint64 revealDeadline) external override {
        if (msg.sender != _organizer) revert NotOrganizer();
        uint256 activeId = _currentRoundId;
        if (activeId != 0 && _rounds[activeId].active) revert RoundStillActive();
        if (entryFee == 0 || commitDeadline <= block.timestamp || revealDeadline <= commitDeadline) {
            revert BadSchedule();
        }

        uint256 newRoundId = activeId + 1;
        _currentRoundId = newRoundId;

        Round storage round = _rounds[newRoundId];
        round.entryFee = entryFee;
        round.commitDeadline = commitDeadline;
        round.revealDeadline = revealDeadline;
        round.pot = 0;
        round.active = true;
        round.settled = false;
        round.winner = address(0);
        round.seed = bytes32(0);
        round.entryCount = 0;

        emit RoundOpened(newRoundId, entryFee, commitDeadline, revealDeadline);
    }

    function batchEnter(bytes32[] calldata commitments) external payable override {
        uint256 roundId = _currentRoundId;
        if (roundId == 0 || !_rounds[roundId].active) revert NoActiveRound();
        Round storage round = _rounds[roundId];
        if (block.timestamp > round.commitDeadline) revert CommitWindowClosed();

        uint256 length = commitments.length;
        if (length == 0) revert EmptyBatch();

        uint256 requiredValue = round.entryFee * length;
        if (msg.value != requiredValue) revert WrongValue();

        round.pot += msg.value;
        for (uint256 i = 0; i < length; i++) {
            uint256 entryId = _nextEntryId;
            _nextEntryId = entryId + 1;
            round.entryCount += 1;
            _entries[entryId] = Entry({roundId: roundId, owner: msg.sender, commitment: commitments[i], revealed: false});
            emit EntryCommitted(roundId, entryId, msg.sender, commitments[i]);
        }
    }

    function batchReveal(uint256[] calldata entryIds, bytes32[] calldata secrets) external override {
        uint256 roundId = _currentRoundId;
        if (roundId == 0 || !_rounds[roundId].active) revert NoActiveRound();
        Round storage round = _rounds[roundId];
        if (block.timestamp <= round.commitDeadline || block.timestamp > round.revealDeadline) {
            revert RevealWindowInactive();
        }

        uint256 length = entryIds.length;
        if (length == 0) revert EmptyBatch();
        if (length != secrets.length) revert LengthMismatch();

        bytes32 rollingSeed = round.seed;
        for (uint256 i = 0; i < length; i++) {
            uint256 entryId = entryIds[i];
            Entry storage entry = _entries[entryId];
            if (entry.roundId != roundId || entry.owner != msg.sender) revert NotEntryOwner();
            if (entry.revealed) revert EntryAlreadyRevealed();

            bytes32 expected = keccak256(abi.encodePacked(msg.sender, roundId, secrets[i]));
            if (entry.commitment != expected) revert CommitmentMismatch();

            entry.revealed = true;
            round.revealedEntryIds.push(entryId);
            rollingSeed = keccak256(abi.encodePacked(rollingSeed, entryId, secrets[i]));
            emit EntryRevealed(roundId, entryId, msg.sender, secrets[i]);
        }
        round.seed = rollingSeed;
    }

    function settleRound() external override {
        uint256 roundId = _currentRoundId;
        if (roundId == 0 || !_rounds[roundId].active) revert NoActiveRound();
        Round storage round = _rounds[roundId];
        if (block.timestamp <= round.revealDeadline) revert RevealWindowStillOpen();
        if (round.settled) revert RoundAlreadySettled();

        round.settled = true;
        round.active = false;

        uint256 prize = round.pot;
        uint256 revealedCount = round.revealedEntryIds.length;
        address recipient;
        bytes32 finalSeed;

        if (revealedCount == 0) {
            recipient = _organizer;
            finalSeed = round.seed;
        } else {
            finalSeed = keccak256(abi.encodePacked(round.seed, block.timestamp));
            uint256 selected = uint256(finalSeed) % revealedCount;
            uint256 winningEntryId = round.revealedEntryIds[selected];
            recipient = _entries[winningEntryId].owner;
        }

        round.winner = recipient;
        emit RoundSettled(roundId, recipient, prize, revealedCount, finalSeed);

        if (prize != 0) {
            (bool ok, ) = recipient.call{value: prize}("");
            if (!ok) revert TransferFailed();
        }
    }

    function organizer() external view override returns (address) {
        return _organizer;
    }

    function currentRoundId() external view override returns (uint256) {
        return _currentRoundId;
    }

    function getRound(uint256 roundId)
        external
        view
        override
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
        )
    {
        Round storage round = _rounds[roundId];
        return (
            round.entryFee,
            round.commitDeadline,
            round.revealDeadline,
            round.pot,
            round.active,
            round.settled,
            round.winner,
            round.revealedEntryIds.length,
            round.seed
        );
    }

    function getEntry(uint256 entryId)
        external
        view
        override
        returns (uint256 roundId, address owner, bytes32 commitment, bool revealed)
    {
        Entry storage entry = _entries[entryId];
        return (entry.roundId, entry.owner, entry.commitment, entry.revealed);
    }

    function totalEntries(uint256 roundId) external view override returns (uint256) {
        return _rounds[roundId].entryCount;
    }
}
