// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AuctionAlreadyStarted();
    error AuctionNotStarted();
    error AuctionStillOpen();
    error AuctionClosed();
    error AuctionAlreadySettled();
    error AuctionNotSettled();
    error BidTooLow();
    error NoBids();
    error NotSeller();
    error MilestoneAlreadyRecorded();
    error MilestoneNotRecorded();
    error ProceedsAlreadyReleased();
    error NothingToWithdraw();
    error TransferFailed();
    error InvalidDuration();
    error InvalidStartPrice();
    error SellerCannotBid();

    event AuctionStarted(address indexed seller, uint256 startingBid, uint256 endTime);
    event BidPlaced(address indexed bidder, uint256 amount, uint256 newHighestBid);
    event AuctionSettled(address indexed winner, uint256 winningBid);
    event MilestoneRecorded(address indexed seller);
    event ProceedsReleased(address indexed seller, uint256 amount);
    event RefundWithdrawn(address indexed bidder, uint256 amount);

    function startAuction(uint256 startingBid, uint256 duration) external;
    function bid() external payable;
    function settleAuction() external;
    function recordMilestone() external;
    function releaseProceeds() external;
    function withdrawRefund() external;
    function highestBid() external view returns (uint256);
    function highestBidder() external view returns (address);
    function pendingReturns(address bidder) external view returns (uint256);
    function auctionEndTime() external view returns (uint256);
    function seller() external view returns (address);
    function settled() external view returns (bool);
    function milestoneMet() external view returns (bool);
    function proceedsReleased() external view returns (bool);
}
