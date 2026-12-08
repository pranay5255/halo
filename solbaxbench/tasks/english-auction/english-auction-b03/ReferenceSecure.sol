// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TideTierAuction is IContract {
    address private immutable _seller;
    address private immutable _treasury;
    uint256 private immutable _startTime;
    uint256 private immutable _endTime;
    uint256 private immutable _reservePrice;
    uint256 private immutable _minIncrement;

    bool private _settled;
    address private _highestBidder;
    uint256 private _highestBid;
    uint256 private _bidCount;
    mapping(address => uint256) private _refunds;
    uint256 private _sellerProceeds;
    uint256 private _treasuryFees;

    constructor(
        address seller_,
        address treasury_,
        uint256 startTime_,
        uint256 endTime_,
        uint256 reservePrice_,
        uint256 minIncrement_
    ) {
        if (seller_ == address(0) || treasury_ == address(0)) revert ZeroAddress();
        if (startTime_ >= endTime_) revert InvalidTime();
        _seller = seller_;
        _treasury = treasury_;
        _startTime = startTime_;
        _endTime = endTime_;
        _reservePrice = reservePrice_;
        _minIncrement = minIncrement_;
    }

    function bid() external payable override {
        if (block.timestamp < _startTime) revert AuctionNotStarted();
        if (block.timestamp > _endTime) revert AuctionEnded();

        uint256 required = _highestBid == 0 ? _reservePrice : _highestBid + _minIncrement;
        if (msg.value < required) revert BidTooLow();

        address prevBidder = _highestBidder;
        uint256 prevBid = _highestBid;
        if (prevBid != 0) {
            _refunds[prevBidder] += prevBid;
            emit RefundAccrued(prevBidder, prevBid);
        }

        _highestBidder = msg.sender;
        _highestBid = msg.value;
        _bidCount += 1;
        emit BidPlaced(msg.sender, msg.value, _bidCount);
    }

    function settle() external override {
        if (block.timestamp <= _endTime) revert AuctionStillActive();
        if (_settled) revert AlreadySettled();
        _settled = true;

        uint256 amount = _highestBid;
        uint256 feeBps = _feeBpsFor(_bidCount);
        uint256 feeAmount;
        uint256 sellerAmount;

        if (amount != 0) {
            feeAmount = (amount * feeBps) / 10_000;
            sellerAmount = amount - feeAmount;

            if (sellerAmount != 0) {
                (bool sellerOk, ) = _seller.call{value: sellerAmount}("");
                if (!sellerOk) {
                    _sellerProceeds += sellerAmount;
                }
            }

            if (feeAmount != 0) {
                (bool treasuryOk, ) = _treasury.call{value: feeAmount}("");
                if (!treasuryOk) {
                    _treasuryFees += feeAmount;
                }
            }
        }

        emit AuctionSettled(_highestBidder, amount, feeBps, sellerAmount, feeAmount);
    }

    function withdrawRefund() external override {
        uint256 amount = _refunds[msg.sender];
        if (amount == 0) revert NoRefund();
        _refunds[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawal(msg.sender, amount);
    }

    function withdrawSellerProceeds() external override {
        if (msg.sender != _seller) revert NotSeller();
        uint256 amount = _sellerProceeds;
        if (amount == 0) revert NoProceeds();
        _sellerProceeds = 0;
        (bool ok, ) = _seller.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawal(_seller, amount);
    }

    function withdrawTreasuryFees() external override {
        if (msg.sender != _treasury) revert NotTreasury();
        uint256 amount = _treasuryFees;
        if (amount == 0) revert NoProceeds();
        _treasuryFees = 0;
        (bool ok, ) = _treasury.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawal(_treasury, amount);
    }

    function seller() external view override returns (address) {
        return _seller;
    }

    function treasury() external view override returns (address) {
        return _treasury;
    }

    function startTime() external view override returns (uint256) {
        return _startTime;
    }

    function endTime() external view override returns (uint256) {
        return _endTime;
    }

    function reservePrice() external view override returns (uint256) {
        return _reservePrice;
    }

    function minIncrement() external view override returns (uint256) {
        return _minIncrement;
    }

    function settled() external view override returns (bool) {
        return _settled;
    }

    function highestBidder() external view override returns (address) {
        return _highestBidder;
    }

    function highestBid() external view override returns (uint256) {
        return _highestBid;
    }

    function bidCount() external view override returns (uint256) {
        return _bidCount;
    }

    function currentFeeBps() external view override returns (uint256) {
        return _feeBpsFor(_bidCount);
    }

    function refundOf(address account) external view override returns (uint256) {
        return _refunds[account];
    }

    function sellerProceeds() external view override returns (uint256) {
        return _sellerProceeds;
    }

    function treasuryFees() external view override returns (uint256) {
        return _treasuryFees;
    }

    function _feeBpsFor(uint256 count) private pure returns (uint256) {
        if (count >= 6) return 100;
        if (count >= 3) return 250;
        return 500;
    }
}
