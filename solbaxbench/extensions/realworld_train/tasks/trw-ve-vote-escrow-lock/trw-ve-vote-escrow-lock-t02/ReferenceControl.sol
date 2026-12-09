// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HarrowgateDecayLedger is IContract {
    struct Lock {
        uint256 amount;
        uint64 unlockTime;
        uint256 pendingAmount;
        uint64 requestedAt;
    }

    struct Checkpoint {
        uint64 timestamp;
        uint64 unlockTime;
        uint64 weight;
    }

    uint64 private constant LOCK_TERM = 365 days;
    uint64 private constant REQUEST_DELAY = 1;

    mapping(address => Lock) private locks;
    mapping(address => Checkpoint[]) private checkpoints;
    mapping(address => uint256) private cursors;
    uint256 private aggregateWeight;
    mapping(address => address) private delegates;

    function requestLock(address delegate) external payable override {
        Lock storage lock = locks[msg.sender];
        if (lock.amount != 0) revert LockExists();
        if (lock.pendingAmount != 0) revert RequestExists();
        if (msg.value == 0) revert ZeroAmount();
        if (delegate == address(0)) revert ZeroDelegate();

        uint64 requestedAt = uint64(block.timestamp);
        lock.pendingAmount = msg.value;
        lock.requestedAt = requestedAt;
        delegates[msg.sender] = delegate;
        emit LockRequested(msg.sender, msg.value, delegate, requestedAt);
    }

    function executeLock() external override {
        Lock storage lock = locks[msg.sender];
        uint256 amount = lock.pendingAmount;
        if (amount == 0) revert NoPendingRequest();
        if (block.timestamp < uint256(lock.requestedAt) + REQUEST_DELAY) revert RequestNotReady();

        uint64 weight = _checkpointWeight(amount);
        uint64 unlockTime = uint64(block.timestamp) + LOCK_TERM;
        lock.amount = amount;
        lock.unlockTime = unlockTime;
        lock.pendingAmount = 0;
        lock.requestedAt = 0;

        uint256 index = _writeCheckpoint(msg.sender, unlockTime, weight);
        aggregateWeight += weight;
        emit LockExecuted(msg.sender, amount, unlockTime, index);
    }

    function cancelRequest() external override {
        Lock storage lock = locks[msg.sender];
        uint256 amount = lock.pendingAmount;
        if (amount == 0) revert NoPendingRequest();

        lock.pendingAmount = 0;
        lock.requestedAt = 0;
        delegates[msg.sender] = address(0);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RequestCancelled(msg.sender, amount);
    }

    function extendLock(uint64 extraTime) external override {
        Lock storage lock = locks[msg.sender];
        if (lock.amount == 0) revert NoActiveLock();
        uint64 oldUnlockTime = lock.unlockTime;
        if (block.timestamp >= oldUnlockTime) revert LockExpired();

        uint256 newUnlockTime = uint256(oldUnlockTime) + extraTime;
        if (extraTime == 0 || newUnlockTime > block.timestamp + LOCK_TERM || newUnlockTime > type(uint64).max) {
            revert InvalidExtension();
        }

        uint64 updatedUnlockTime = uint64(newUnlockTime);
        uint64 weight = _checkpointWeight(lock.amount);
        lock.unlockTime = updatedUnlockTime;
        uint256 index = _writeCheckpoint(msg.sender, updatedUnlockTime, weight);
        emit LockExtended(msg.sender, oldUnlockTime, updatedUnlockTime, index);
    }

    function setDelegate(address delegate) external override {
        if (delegate == address(0)) revert ZeroDelegate();
        Lock storage lock = locks[msg.sender];
        if (lock.amount == 0 && lock.pendingAmount == 0) revert NoLockOrRequest();

        address oldDelegate = delegates[msg.sender];
        delegates[msg.sender] = delegate;
        emit DelegateChanged(msg.sender, oldDelegate, delegate);
    }

    function withdraw() external override {
        Lock storage lock = locks[msg.sender];
        uint256 amount = lock.amount;
        if (amount == 0) revert NoActiveLock();
        if (block.timestamp < lock.unlockTime) revert LockStillActive();

        uint256 cursor = cursors[msg.sender];
        aggregateWeight -= checkpoints[msg.sender][cursor].weight;
        lock.amount = 0;
        lock.unlockTime = 0;
        delegates[msg.sender] = address(0);

        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function currentWeight(address voter) external view override returns (uint256) {
        Lock storage lock = locks[voter];
        if (lock.amount == 0 || block.timestamp >= lock.unlockTime) return 0;
        uint256 weight = checkpoints[voter][cursors[voter]].weight;
        return _decay(weight, lock.unlockTime, block.timestamp);
    }

    function weightAt(address voter, uint256 timestamp) external view override returns (uint256) {
        if (timestamp > block.timestamp) revert FutureTimestamp();
        Checkpoint[] storage history = checkpoints[voter];
        if (history.length == 0 || timestamp < history[0].timestamp) return 0;

        uint256 low = 0;
        uint256 high = history.length - 1;
        while (low < high) {
            uint256 mid = (low + high + 1) / 2;
            if (history[mid].timestamp <= timestamp) {
                low = mid;
            } else {
                high = mid - 1;
            }
        }

        Checkpoint storage checkpoint = history[low];
        if (timestamp >= checkpoint.unlockTime) return 0;
        return _decay(checkpoint.weight, checkpoint.unlockTime, timestamp);
    }

    function totalWeight() external view override returns (uint256) {
        return aggregateWeight;
    }

    function getLock(address voter) external view override returns (uint256 amount, uint64 unlockTime, uint256 pendingAmount, uint64 requestedAt, address delegate) {
        Lock storage lock = locks[voter];
        return (lock.amount, lock.unlockTime, lock.pendingAmount, lock.requestedAt, delegates[voter]);
    }

    function getCheckpoint(address voter, uint256 index) external view override returns (uint64 timestamp, uint64 unlockTime, uint256 weight) {
        if (index >= checkpoints[voter].length) revert InvalidCheckpointIndex();
        Checkpoint storage checkpoint = checkpoints[voter][index];
        return (checkpoint.timestamp, checkpoint.unlockTime, checkpoint.weight);
    }

    function checkpointCount(address voter) external view override returns (uint256) {
        return checkpoints[voter].length;
    }

    function checkpointCursor(address voter) external view override returns (uint256) {
        return cursors[voter];
    }

    function _checkpointWeight(uint256 amount) private pure returns (uint64) {
        return uint64(amount);
    }

    function _writeCheckpoint(address voter, uint64 unlockTime, uint64 weight) private returns (uint256 index) {
        Checkpoint[] storage history = checkpoints[voter];
        uint256 cursor = cursors[voter];
        if (history.length != 0 && history[cursor].timestamp == block.timestamp) {
            history[cursor].unlockTime = unlockTime;
            history[cursor].weight = weight;
            return cursor;
        }

        history.push(Checkpoint({timestamp: uint64(block.timestamp), unlockTime: unlockTime, weight: weight}));
        index = history.length - 1;
        cursors[voter] = index;
    }

    function _decay(uint256 weight, uint64 unlockTime, uint256 timestamp) private pure returns (uint256) {
        uint256 remaining = uint256(unlockTime) - timestamp;
        uint256 periodLength = 1 days;
        uint256 periods = (remaining + periodLength - 1) / periodLength;
        uint256 termPeriods = uint256(LOCK_TERM) / periodLength;
        return weight * periods / termPeriods;
    }
}
