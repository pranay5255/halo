// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HearthVoteEscrow is IContract {
    struct Checkpoint {
        uint64 blockNumber;
        uint256 weight;
    }

    uint256 private constant PERIOD = 1 days;

    uint64 private immutable lockTerm;
    uint256 private immutable accountCap;

    mapping(address => uint256) private lockedAmount;
    mapping(address => uint64) private unlockAt;
    mapping(address => Checkpoint) private checkpoints;

    constructor(uint64 term, uint256 cap) {
        lockTerm = term;
        accountCap = cap;
    }

    function lock() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 total = lockedAmount[msg.sender] + msg.value;
        if (total > accountCap) revert CapExceeded();
        lockedAmount[msg.sender] = total;
        uint64 at = uint64(block.timestamp) + lockTerm;
        unlockAt[msg.sender] = at;
        emit Locked(msg.sender, msg.value, at);
    }

    function unlock() external override {
        uint256 amount = lockedAmount[msg.sender];
        if (amount == 0) revert NoLock();
        if (block.timestamp < unlockAt[msg.sender]) revert LockActive();
        lockedAmount[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Unlocked(msg.sender, amount);
    }

    function checkpoint() external override {
        if (lockedAmount[msg.sender] == 0) revert NoLock();
        uint256 w = _weight(msg.sender);
        checkpoints[msg.sender] = Checkpoint(uint64(block.number), w);
        emit Checkpointed(msg.sender, w);
    }

    function weightOf(address account) external view override returns (uint256) {
        return _weight(account);
    }

    function lockedOf(address account) external view override returns (uint256) {
        return lockedAmount[account];
    }

    function unlockTimeOf(address account) external view override returns (uint64) {
        return unlockAt[account];
    }

    function getPastWeight(address account, uint256 blockNumber) external view override returns (uint256) {
        Checkpoint storage cp = checkpoints[account];
        if (cp.blockNumber == 0 || blockNumber < cp.blockNumber) revert NoCheckpoint();
        return cp.weight;
    }

    function _weight(address account) private view returns (uint256) {
        uint256 amount = lockedAmount[account];
        uint64 at = unlockAt[account];
        if (amount == 0 || at <= block.timestamp) return 0;
        uint256 remaining = uint256(at) - block.timestamp;
        uint256 periodsLeft = (remaining + PERIOD - 1) / PERIOD;
        uint256 totalPeriods = uint256(lockTerm) / PERIOD;
        return amount * periodsLeft / totalPeriods;
    }
}
