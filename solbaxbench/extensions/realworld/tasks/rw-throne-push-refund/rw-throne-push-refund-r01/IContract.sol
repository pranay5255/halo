// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroBid();
    error BidTooLow();
    error ContributionCapExceeded(uint256 attemptedTotal, uint256 cap);
    error NoRefund();
    error TransferFailed();
    error RefundFailed();

    event SeatTaken(address indexed bidder, uint256 amount, address indexed previousHolder, uint256 refundAmount);
    event RefundClaimed(address indexed account, uint256 amount);

    function bid() external payable;
    function claimRefund() external;
    function currentHolder() external view returns (address);
    function highestBid() external view returns (uint256);
    function totalContributed(address account) external view returns (uint256);
    function pendingRefund(address account) external view returns (uint256);
    function contributionCap() external view returns (uint256);
}
