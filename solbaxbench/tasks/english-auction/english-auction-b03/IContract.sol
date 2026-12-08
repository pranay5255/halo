// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error InvalidTime();
    error AuctionNotStarted();
    error AuctionEnded();
    error AuctionStillActive();
    error AlreadySettled();
    error BidTooLow();
    error NoRefund();
    error NoProceeds();
    error NotSeller();
    error NotTreasury();
    error TransferFailed();

    event BidPlaced(address indexed bidder, uint256 amount, uint256 bidCount);
    event RefundAccrued(address indexed bidder, uint256 amount);
    event AuctionSettled(address indexed winner, uint256 winningBid, uint256 feeBps, uint256 sellerAmount, uint256 treasuryAmount);
    event Withdrawal(address indexed recipient, uint256 amount);

    function bid() external payable;
    function settle() external;
    function withdrawRefund() external;
    function withdrawSellerProceeds() external;
    function withdrawTreasuryFees() external;

    function seller() external view returns (address);
    function treasury() external view returns (address);
    function startTime() external view returns (uint256);
    function endTime() external view returns (uint256);
    function reservePrice() external view returns (uint256);
    function minIncrement() external view returns (uint256);
    function settled() external view returns (bool);
    function highestBidder() external view returns (address);
    function highestBid() external view returns (uint256);
    function bidCount() external view returns (uint256);
    function currentFeeBps() external view returns (uint256);
    function refundOf(address account) external view returns (uint256);
    function sellerProceeds() external view returns (uint256);
    function treasuryFees() external view returns (uint256);
}
