// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotInitialized();
    error AlreadyInitialized();
    error NotSeller();
    error ZeroAmount();
    error InvalidDuration();
    error AuctionAlreadyActive();
    error AuctionNotActive();
    error AuctionEnded();
    error ZeroBid();
    error BidTooLow();
    error RefundFailed();
    error NoBids();
    error SettlementNotRequested();
    error SettlementTooEarly();
    error AlreadySettled();
    error TransferFailed();

    event Initialized(address indexed seller);
    event Funded(address indexed from, uint256 amount);
    event AuctionStarted(uint256 endTime);
    event BidPlaced(address indexed bidder, uint256 amount);
    event PreviousBidRefunded(address indexed bidder, uint256 amount);
    event SettlementRequested(uint256 requestedAt);
    event Settled(address indexed winner, uint256 amount);

    function initialize() external;
    function fund() external payable;
    function startAuction(uint256 duration) external;
    function bid() external payable;
    function requestSettlement() external;
    function executeSettlement() external;
    function seller() external view returns (address);
    function isInitialized() external view returns (bool);
    function isActive() external view returns (bool);
    function endTime() external view returns (uint256);
    function highestBidder() external view returns (address);
    function highestBid() external view returns (uint256);
    function settlementRequested() external view returns (bool);
    function settlementRequestedAt() external view returns (uint256);
    function isSettled() external view returns (bool);
    function settlementDelay() external view returns (uint256);
}
