// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error Closed();
    error BidTooLow();
    error NoBid();
    error NoRefund();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event BidPlaced(address indexed bidder, uint256 amount);
    event Settled(address indexed winner, uint256 amount);
    event RefundWithdrawn(address indexed bidder, uint256 amount);

    function setOperator(address newOperator) external;
    function bid() external payable;
    function settle() external;
    function withdrawRefund() external;
    function admin() external view returns (address);
    function operator() external view returns (address);
    function beneficiary() external view returns (address);
    function highestBidder() external view returns (address);
    function highestBid() external view returns (uint256);
    function closed() external view returns (bool);
    function refundOf(address account) external view returns (uint256);
}
