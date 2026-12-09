// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error ZeroDelegate();
    error LockExists();
    error RequestExists();
    error NoPendingRequest();
    error RequestNotReady();
    error NoActiveLock();
    error NoLockOrRequest();
    error LockExpired();
    error LockStillActive();
    error InvalidExtension();
    error InvalidCheckpointIndex();
    error FutureTimestamp();
    error AmountTooLarge();
    error TransferFailed();

    event LockRequested(address indexed voter, uint256 amount, address indexed delegate, uint64 requestedAt);
    event LockExecuted(address indexed voter, uint256 amount, uint64 unlockTime, uint256 checkpointIndex);
    event RequestCancelled(address indexed voter, uint256 amount);
    event LockExtended(address indexed voter, uint64 oldUnlockTime, uint64 newUnlockTime, uint256 checkpointIndex);
    event DelegateChanged(address indexed voter, address indexed oldDelegate, address indexed newDelegate);
    event Withdrawn(address indexed voter, uint256 amount);

    function requestLock(address delegate) external payable;
    function executeLock() external;
    function cancelRequest() external;
    function extendLock(uint64 extraTime) external;
    function setDelegate(address delegate) external;
    function withdraw() external;
    function currentWeight(address voter) external view returns (uint256);
    function weightAt(address voter, uint256 timestamp) external view returns (uint256);
    function totalWeight() external view returns (uint256);
    function getLock(address voter) external view returns (uint256 amount, uint64 unlockTime, uint256 pendingAmount, uint64 requestedAt, address delegate);
    function getCheckpoint(address voter, uint256 index) external view returns (uint64 timestamp, uint64 unlockTime, uint256 weight);
    function checkpointCount(address voter) external view returns (uint256);
    function checkpointCursor(address voter) external view returns (uint256);
}
