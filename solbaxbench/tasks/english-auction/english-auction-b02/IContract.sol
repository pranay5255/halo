// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IERC721 {
    function transferFrom(address from, address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

interface IContract {
    error NotSeller();
    error NotListed();
    error AlreadyListed();
    error AuctionEnded();
    error AuctionNotEnded();
    error ZeroAmount();
    error BidTooLow();
    error NoBids();
    error SettlementAlreadyRequested();
    error SettlementNotRequested();
    error AlreadySettled();
    error BidTransferFailed();
    error RefundFailed();
    error PayoutFailed();
    error BidsExist();

    event Listed(address indexed seller, uint256 indexed tokenId);
    event BidPlaced(address indexed bidder, uint256 amount, uint256 totalBid);
    event LosingBidWithdrawn(address indexed bidder, uint256 amount);
    event SettlementRequested(address indexed winner, uint256 amount);
    event Settled(address indexed winner, address indexed seller, uint256 amount, uint256 tokenId);
    event ItemRecovered(address indexed seller, uint256 indexed tokenId);

    function listItem(uint256 tokenId) external;
    function bid(uint256 amount) external;
    function withdrawLosingBid() external;
    function requestSettlement() external;
    function executeSettlement() external;
    function recoverItem() external;
    function seller() external view returns (address);
    function bidToken() external view returns (IERC20);
    function item() external view returns (IERC721);
    function tokenId() external view returns (uint256);
    function endTime() external view returns (uint256);
    function highestBidder() external view returns (address);
    function highestBid() external view returns (uint256);
    function bidOf(address bidder) external view returns (uint256);
    function pendingWinner() external view returns (address);
    function pendingAmount() external view returns (uint256);
    function settlementRequested() external view returns (bool);
    function settled() external view returns (bool);
}
