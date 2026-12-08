// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ZephyrCrateRaffle is IContract {
    bool private _started;
    uint256 private _ticketPrice;
    uint256 private _commitDeadline;
    uint256 private _revealDeadline;
    bool private _settlementRequested;
    bool private _executed;

    address[] private _entrants;
    mapping(address => bytes32) private _commitments;
    mapping(address => bool) private _revealed;
    mapping(address => bytes32) private _secrets;

    function startRaffle(uint256 ticketPrice_, uint256 commitDuration, uint256 revealDuration) external override {
        if (_started) revert AlreadyStarted();
        _started = true;
        _ticketPrice = ticketPrice_;
        _commitDeadline = block.timestamp + commitDuration;
        _revealDeadline = _commitDeadline + revealDuration;
        emit RaffleStarted(ticketPrice_, _commitDeadline, _revealDeadline);
    }

    function commit(bytes32 commitment) external payable override {
        if (!_started) revert NotStarted();
        if (block.timestamp > _commitDeadline) revert CommitPhaseClosed();
        if (commitment == bytes32(0)) revert ZeroCommitment();
        if (msg.value != _ticketPrice) revert WrongTicketPrice();
        if (_commitments[msg.sender] != bytes32(0)) revert DuplicateCommitment();
        _commitments[msg.sender] = commitment;
        _entrants.push(msg.sender);
        emit Committed(msg.sender, commitment);
    }

    function reveal(bytes32 secret) external override {
        if (!_started) revert NotStarted();
        if (block.timestamp <= _commitDeadline) revert RevealTooEarly();
        if (block.timestamp > _revealDeadline) revert RevealPhaseClosed();
        bytes32 stored = _commitments[msg.sender];
        if (stored == bytes32(0)) revert NoCommitment();
        if (_revealed[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encodePacked(secret, msg.sender)) != stored) revert BadReveal();
        _revealed[msg.sender] = true;
        _secrets[msg.sender] = secret;
        emit Revealed(msg.sender, secret);
    }

    function requestSettlement() external override {
        if (!_started) revert NotStarted();
        if (block.timestamp <= _revealDeadline) revert RevealPhaseOpen();
        if (_settlementRequested) revert AlreadyRequested();
        _settlementRequested = true;
        emit SettlementRequested(msg.sender, block.timestamp);
    }

    function executeSettlement() external override {
        if (!_settlementRequested) revert NotRequested();
        if (_executed) revert AlreadyExecuted();

        uint256 count;
        uint256 sum;
        for (uint256 i = 0; i < _entrants.length; i++) {
            address entrant = _entrants[i];
            if (_revealed[entrant]) {
                count += 1;
                sum += uint256(_secrets[entrant]);
            }
        }
        if (count == 0) revert NoRevealedEntries();

        uint256 target = sum % count;
        address winner;
        uint256 seen;
        for (uint256 i = 0; i < _entrants.length; i++) {
            address entrant = _entrants[i];
            if (_revealed[entrant]) {
                if (seen == target) {
                    winner = entrant;
                    break;
                }
                seen += 1;
            }
        }

        _executed = true;
        uint256 prize = address(this).balance;
        (bool ok, ) = winner.call{value: prize}("");
        if (ok) {
            emit PrizePaid(winner, prize);
        } else {
            emit PrizeUnclaimed(winner, prize);
        }
        emit SettlementExecuted(winner, prize, count);
    }

    function started() external view override returns (bool) {
        return _started;
    }

    function ticketPrice() external view override returns (uint256) {
        return _ticketPrice;
    }

    function commitDeadline() external view override returns (uint256) {
        return _commitDeadline;
    }

    function revealDeadline() external view override returns (uint256) {
        return _revealDeadline;
    }

    function entrantCount() external view override returns (uint256) {
        return _entrants.length;
    }

    function commitmentOf(address entrant) external view override returns (bytes32) {
        return _commitments[entrant];
    }

    function isRevealed(address entrant) external view override returns (bool) {
        return _revealed[entrant];
    }

    function settlementRequested() external view override returns (bool) {
        return _settlementRequested;
    }

    function executed() external view override returns (bool) {
        return _executed;
    }
}
