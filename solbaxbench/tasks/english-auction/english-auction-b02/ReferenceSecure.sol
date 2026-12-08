// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "./IContract.sol";

contract MarbleStairAuction is IContract {
    IERC20 private immutable bidTokenAddress;
    IERC721 private immutable itemAddress;
    address private immutable sellerAddress;
    uint256 private immutable endTimeValue;

    bool private listed;
    uint256 private itemTokenId;
    address private topBidder;
    uint256 private topBid;
    mapping(address => uint256) private bids;

    address private pendingBidder;
    uint256 private pendingBidAmount;
    bool private requested;
    bool private done;

    constructor(IERC20 bidToken_, IERC721 item_, uint256 duration_) {
        bidTokenAddress = bidToken_;
        itemAddress = item_;
        sellerAddress = msg.sender;
        endTimeValue = block.timestamp + duration_;
    }

    function listItem(uint256 tokenId_) external override {
        if (msg.sender != sellerAddress) revert NotSeller();
        if (listed) revert AlreadyListed();
        if (block.timestamp >= endTimeValue) revert AuctionEnded();
        itemAddress.transferFrom(sellerAddress, address(this), tokenId_);
        itemTokenId = tokenId_;
        listed = true;
        emit Listed(sellerAddress, tokenId_);
    }

    function bid(uint256 amount) external override {
        if (!listed) revert NotListed();
        if (block.timestamp >= endTimeValue) revert AuctionEnded();
        if (amount == 0) revert ZeroAmount();
        if (!bidTokenAddress.transferFrom(msg.sender, address(this), amount)) revert BidTransferFailed();
        uint256 total = bids[msg.sender] + amount;
        if (total <= topBid) revert BidTooLow();
        bids[msg.sender] = total;
        topBidder = msg.sender;
        topBid = total;
        emit BidPlaced(msg.sender, amount, total);
    }

    function withdrawLosingBid() external override {
        if (block.timestamp < endTimeValue) revert AuctionNotEnded();
        if (msg.sender == topBidder) revert ZeroAmount();
        uint256 amount = bids[msg.sender];
        if (amount == 0) revert ZeroAmount();
        bids[msg.sender] = 0;
        if (!bidTokenAddress.transfer(msg.sender, amount)) revert RefundFailed();
        emit LosingBidWithdrawn(msg.sender, amount);
    }

    function requestSettlement() external override {
        if (done) revert AlreadySettled();
        if (!listed) revert NotListed();
        if (block.timestamp < endTimeValue) revert AuctionNotEnded();
        if (requested) revert SettlementAlreadyRequested();
        if (topBidder == address(0)) revert NoBids();
        pendingBidder = topBidder;
        pendingBidAmount = topBid;
        requested = true;
        emit SettlementRequested(pendingBidder, pendingBidAmount);
    }

    function executeSettlement() external override {
        if (done) revert AlreadySettled();
        if (!requested) revert SettlementNotRequested();
        address winner = pendingBidder;
        uint256 amount = pendingBidAmount;
        uint256 itemId = itemTokenId;
        done = true;
        requested = false;
        itemAddress.transferFrom(address(this), winner, itemId);
        if (!bidTokenAddress.transfer(sellerAddress, amount)) revert PayoutFailed();
        emit Settled(winner, sellerAddress, amount, itemId);
    }

    function recoverItem() external override {
        if (msg.sender != sellerAddress) revert NotSeller();
        if (!listed) revert NotListed();
        if (block.timestamp < endTimeValue) revert AuctionNotEnded();
        if (!done && topBidder != address(0)) revert BidsExist();
        uint256 itemId = itemTokenId;
        listed = false;
        itemAddress.transferFrom(address(this), sellerAddress, itemId);
        emit ItemRecovered(sellerAddress, itemId);
    }

    function seller() external view override returns (address) {
        return sellerAddress;
    }

    function bidToken() external view override returns (IERC20) {
        return bidTokenAddress;
    }

    function item() external view override returns (IERC721) {
        return itemAddress;
    }

    function tokenId() external view override returns (uint256) {
        return itemTokenId;
    }

    function endTime() external view override returns (uint256) {
        return endTimeValue;
    }

    function highestBidder() external view override returns (address) {
        return topBidder;
    }

    function highestBid() external view override returns (uint256) {
        return topBid;
    }

    function bidOf(address bidder) external view override returns (uint256) {
        return bids[bidder];
    }

    function pendingWinner() external view override returns (address) {
        return pendingBidder;
    }

    function pendingAmount() external view override returns (uint256) {
        return pendingBidAmount;
    }

    function settlementRequested() external view override returns (bool) {
        return requested;
    }

    function settled() external view override returns (bool) {
        return done;
    }
}
