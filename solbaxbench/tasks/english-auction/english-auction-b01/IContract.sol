// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroBid();
    error BidTooLow(uint256 required);
    error CapExceeded(uint256 cap);
    error NoBids();
    error AlreadySettled();
    error NotSettled();
    error NotSeller();
    error NotWinner();
    error NothingToRefund();
    error TransferFailed();

    event BidPlaced(address indexed bidder, uint256 amount, uint256 totalContributed);
    event Settled(address indexed winner, uint256 winningBid);
    event RefundClaimed(address indexed bidder, uint256 amount);

    function bid() external payable;
    function settle() external;
    function claimRefund() external;
    function seller() external view returns (address);
    function capPerAccount() external view returns (uint256);
    function minIncrement() external view returns (uint256);
    function highestBid() external view returns (uint256);
    function highestBidder() external view returns (address);
    function contributedOf(address account) external view returns (uint256);
    function isSettled() external view returns (bool);
}
