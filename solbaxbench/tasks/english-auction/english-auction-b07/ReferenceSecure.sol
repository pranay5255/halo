// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HarborMilestoneAuction is IContract {
    address private _seller;
    uint256 private _startingBid;
    uint256 private _highestBid;
    address private _highestBidder;
    uint256 private _auctionEndTime;
    mapping(address => uint256) private _pendingReturns;
    bool private _started;
    bool private _settled;
    bool private _milestoneMet;
    bool private _proceedsReleased;

    function startAuction(uint256 startingBid, uint256 duration) external override {
        if (_started) revert AuctionAlreadyStarted();
        if (startingBid == 0) revert InvalidStartPrice();
        if (duration == 0) revert InvalidDuration();
        _started = true;
        _seller = msg.sender;
        _startingBid = startingBid;
        _auctionEndTime = block.timestamp + duration;
        emit AuctionStarted(msg.sender, startingBid, _auctionEndTime);
    }

    function bid() external payable override {
        if (!_started) revert AuctionNotStarted();
        if (_settled) revert AuctionAlreadySettled();
        if (block.timestamp >= _auctionEndTime) revert AuctionClosed();
        if (msg.sender == _seller) revert SellerCannotBid();
        uint256 minimum = _highestBidder == address(0) ? _startingBid : _highestBid + 1;
        if (msg.value < minimum) revert BidTooLow();
        if (_highestBidder != address(0)) {
            _pendingReturns[_highestBidder] += _highestBid;
        }
        _highestBid = msg.value;
        _highestBidder = msg.sender;
        emit BidPlaced(msg.sender, msg.value, msg.value);
    }

    function settleAuction() external override {
        if (!_started) revert AuctionNotStarted();
        if (_settled) revert AuctionAlreadySettled();
        if (block.timestamp < _auctionEndTime) revert AuctionStillOpen();
        if (_highestBidder == address(0)) revert NoBids();
        _settled = true;
        emit AuctionSettled(_highestBidder, _highestBid);
    }

    function recordMilestone() external override {
        if (!_settled) revert AuctionNotSettled();
        if (msg.sender != _seller) revert NotSeller();
        if (_milestoneMet) revert MilestoneAlreadyRecorded();
        _milestoneMet = true;
        emit MilestoneRecorded(msg.sender);
    }

    function releaseProceeds() external override {
        if (!_settled) revert AuctionNotSettled();
        if (!_milestoneMet) revert MilestoneNotRecorded();
        if (_proceedsReleased) revert ProceedsAlreadyReleased();
        if (msg.sender != _seller) revert NotSeller();
        uint256 amount = _highestBid;
        _proceedsReleased = true;
        (bool ok, ) = _seller.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit ProceedsReleased(_seller, amount);
    }

    function withdrawRefund() external override {
        uint256 amount = _pendingReturns[msg.sender];
        if (amount == 0) revert NothingToWithdraw();
        _pendingReturns[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundWithdrawn(msg.sender, amount);
    }

    function highestBid() external view override returns (uint256) {
        return _highestBid;
    }

    function highestBidder() external view override returns (address) {
        return _highestBidder;
    }

    function pendingReturns(address bidder) external view override returns (uint256) {
        return _pendingReturns[bidder];
    }

    function auctionEndTime() external view override returns (uint256) {
        return _auctionEndTime;
    }

    function seller() external view override returns (address) {
        return _seller;
    }

    function settled() external view override returns (bool) {
        return _settled;
    }

    function milestoneMet() external view override returns (bool) {
        return _milestoneMet;
    }

    function proceedsReleased() external view override returns (bool) {
        return _proceedsReleased;
    }
}
