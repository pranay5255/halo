// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfiguration();
    error ZeroAmount();
    error ContributionCapExceeded();
    error EpochSettled();
    error InsufficientReceipts();
    error OnlyOperator();
    error AlreadySettled();
    error InvalidRate();
    error NotSettled();
    error UnknownRequest();
    error AlreadyClaimed();
    error TransferFailed();

    event Contributed(address indexed account, uint256 amount, uint256 lifetimeContribution);
    event ExitRequested(address indexed account, uint256 indexed requestId, uint256 receiptAmount);
    event Settled(uint256 rate, uint256 queuedReceiptAmount);
    event Claimed(uint256 indexed requestId, address indexed recipient, uint256 assets);

    function contribute() external payable;
    function requestExit(uint256 receiptAmount) external;
    function settle(uint256 rate, uint256 maxPayments) external;
    function claim(uint256 requestId) external;
    function accountState(address account) external view returns (uint256 lifetimeContribution, uint256 receiptBalance);
    function queueState() external view returns (uint256 queuedReceiptAmount, uint256 settledRate, uint256 claimCursor);
    function requestCount() external view returns (uint256);
    function requestAt(uint256 requestId) external view returns (address recipient, uint256 receiptAmount, bool claimed);
}
