// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract QuarryLumenXorRaffle is IContract {
    uint256 private constant COMMIT_WINDOW = 1 days;
    uint256 private constant REVEAL_WINDOW = 1 days;

    uint256 private immutable startTime;
    bytes32 private seedXor;
    uint256 private count;
    bool private done;
    address private winningEntrant;
    mapping(address => bytes32) private commitments;
    mapping(address => bool) private revealed;
    mapping(address => uint256) private prizes;
    address[] private revealedEntrants;

    constructor() {
        startTime = block.timestamp;
    }

    receive() external payable {}

    function commitDeadline() public view override returns (uint256) {
        return startTime + COMMIT_WINDOW;
    }

    function revealDeadline() public view override returns (uint256) {
        return startTime + COMMIT_WINDOW + REVEAL_WINDOW;
    }

    function commitmentOf(address entrant) external view override returns (bytes32) {
        return commitments[entrant];
    }

    function revealedOf(address entrant) external view override returns (bool) {
        return revealed[entrant];
    }

    function combinedSeed() external view override returns (bytes32) {
        return keccak256(abi.encode(seedXor));
    }

    function winner() external view override returns (address) {
        return winningEntrant;
    }

    function prizeOf(address account) external view override returns (uint256) {
        return prizes[account];
    }

    function revealedCount() external view override returns (uint256) {
        return count;
    }

    function settled() external view override returns (bool) {
        return done;
    }

    function commit(bytes32 commitment) external override {
        if (block.timestamp >= commitDeadline()) revert EntryClosed();
        if (commitment == bytes32(0)) revert ZeroCommitment();
        if (commitments[msg.sender] != bytes32(0)) revert AlreadyCommitted();
        commitments[msg.sender] = commitment;
        emit Committed(msg.sender, commitment);
    }

    function reveal(bytes32 secret) external override {
        if (block.timestamp < commitDeadline()) revert RevealNotOpen();
        if (block.timestamp >= revealDeadline()) revert RevealClosed();
        bytes32 commitment = commitments[msg.sender];
        if (commitment == bytes32(0)) revert NothingToReveal();
        if (revealed[msg.sender]) revert AlreadyRevealed();
        if (keccak256(abi.encode(msg.sender, secret)) != commitment) revert InvalidReveal();
        revealed[msg.sender] = true;
        seedXor ^= secret;
        revealedEntrants.push(msg.sender);
        count += 1;
        emit Revealed(msg.sender, secret);
    }

    function settle() external override {
        if (block.timestamp < revealDeadline()) revert RevealPhaseNotEnded();
        if (done) revert AlreadySettled();
        if (count == 0) revert NoWinner();
        bytes32 seed = keccak256(abi.encode(seedXor, block.timestamp, block.number, block.prevrandao));
        address selected = revealedEntrants[uint256(seed) % count];
        done = true;
        winningEntrant = selected;
        prizes[selected] += address(this).balance;
        emit Settled(selected, prizes[selected]);
    }

    function claimPrize() external override {
        uint256 amount = prizes[msg.sender];
        if (amount == 0) revert NoPrize();
        prizes[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit PrizeClaimed(msg.sender, amount);
    }
}
