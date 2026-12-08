// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error BidTooLow(uint256 required);
    error NoPendingBid();
    error TransferFailed();

    event BidRequested(address indexed bidder, uint256 amount);
    event RefundCredited(address indexed account, uint256 amount);
    event SeatTaken(address indexed holder, uint256 bid, address indexed previousHolder);
    event RefundWithdrawn(address indexed account, uint256 amount);

    function requestBid() external payable;
    function executeBid() external;
    function withdrawRefund() external;
    function holder() external view returns (address);
    function topBid() external view returns (uint256);
    function pendingBidder() external view returns (address);
    function pendingAmount() external view returns (uint256);
    function hasPendingBid() external view returns (bool);
    function refundOf(address account) external view returns (uint256);
}
