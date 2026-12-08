// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AuctionEnded();
    error AuctionStillActive();
    error AlreadySettled();
    error BidTooLow();
    error ValueMismatch();
    error LengthMismatch();
    error InvalidBidder();
    error NothingToWithdraw();
    error TransferFailed();

    event BidPlaced(address indexed bidder, uint256 amount);
    event ClaimAccrued(address indexed account, uint256 amount);
    event ClaimPaid(address indexed account, uint256 amount);
    event ClaimPaymentFailed(address indexed account, uint256 amount);
    event Settled(address indexed winner, uint256 winningBid);

    function placeBid(uint256 amount) external payable;
    function placeBidBatch(address[] calldata bidders, uint256[] calldata amounts) external payable;
    function settle() external;
    function withdrawClaimable() external;
    function batchPayout(address[] calldata recipients) external;
    function seller() external view returns (address);
    function auctionEnd() external view returns (uint64);
    function highestBidder() external view returns (address);
    function highestBid() external view returns (uint256);
    function settled() external view returns (bool);
    function claimable(address account) external view returns (uint256);
}
