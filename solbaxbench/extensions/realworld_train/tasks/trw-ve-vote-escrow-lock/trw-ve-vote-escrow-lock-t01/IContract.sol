// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error CapExceeded();
    error NoLock();
    error LockActive();
    error NoCheckpoint();
    error TransferFailed();

    event Locked(address indexed account, uint256 amount, uint64 unlockAt);
    event Unlocked(address indexed account, uint256 amount);
    event Checkpointed(address indexed account, uint256 weight);

    function lock() external payable;
    function unlock() external;
    function checkpoint() external;
    function weightOf(address account) external view returns (uint256);
    function lockedOf(address account) external view returns (uint256);
    function unlockTimeOf(address account) external view returns (uint64);
    function getPastWeight(address account, uint256 blockNumber) external view returns (uint256);
}
