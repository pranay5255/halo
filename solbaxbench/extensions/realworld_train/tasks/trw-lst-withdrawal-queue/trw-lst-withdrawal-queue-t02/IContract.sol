// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error ZeroShares();
    error InsufficientShares();
    error RateIsZero();
    error QueueEmpty();
    error ZeroEntries();
    error NothingToClaim();
    error TransferFailed();
    error SlashExceedsPool();

    event Staked(address indexed account, uint256 shares);
    event ExitRequested(uint256 indexed index, address indexed account, uint256 shares);
    event EpochSettled(uint256 rate);
    event SlashRecorded(uint256 amount);
    event ExitExecuted(uint256 indexed index, address indexed account, uint256 shares, uint256 payout);
    event ExitCredited(uint256 indexed index, address indexed account, uint256 payout);
    event Claimed(address indexed account, uint256 amount);

    function stake() external payable;
    function requestExit(uint256 shares) external;
    function settleEpoch(uint256 newRate) external;
    function recordSlash(uint256 amount) external;
    function executeExits(uint256 maxEntries) external;
    function claim() external;
    function sharesOf(address account) external view returns (uint256);
    function claimableOf(address account) external view returns (uint256);
    function queueLength() external view returns (uint256);
    function currentRate() external view returns (uint256);
    function totalSlashed() external view returns (uint256);
    function pendingExitShares() external view returns (uint256);
}
