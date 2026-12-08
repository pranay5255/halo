// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract JuniperBatchAuction is IContract {
    address private immutable _seller;
    uint64 private immutable _auctionEnd;

    address private _highestBidder;
    uint256 private _highestBid;
    bool private _settled;
    mapping(address => uint256) private _claimable;

    constructor(address seller_, uint64 auctionEnd_) {
        _seller = seller_;
        _auctionEnd = auctionEnd_;
    }

    function placeBid(uint256 amount) external payable override {
        uint256 used = _applyBid(msg.sender, amount);
        if (used != msg.value) revert ValueMismatch();
    }

    function placeBidBatch(address[] calldata bidders, uint256[] calldata amounts) external payable override {
        if (bidders.length != amounts.length) revert LengthMismatch();

        uint256 used;
        for (uint256 i = 0; i < bidders.length; i++) {
            used += _applyBid(bidders[i], amounts[i]);
        }

        if (used != msg.value) revert ValueMismatch();
    }

    function settle() external override {
        if (block.timestamp < _auctionEnd) revert AuctionStillActive();
        if (_settled) revert AlreadySettled();

        _settled = true;
        if (_highestBid != 0) {
            _claimable[_seller] += _highestBid;
            emit ClaimAccrued(_seller, _highestBid);
        }
        emit Settled(_highestBidder, _highestBid);
    }

    function withdrawClaimable() external override {
        uint256 amount = _claimable[msg.sender];
        if (amount == 0) revert NothingToWithdraw();

        _claimable[msg.sender] = 0;
        (bool ok, ) = payable(msg.sender).call{value: amount}("");
        if (!ok) {
            _claimable[msg.sender] = amount;
            revert TransferFailed();
        }

        emit ClaimPaid(msg.sender, amount);
    }

    function batchPayout(address[] calldata recipients) external override {
        for (uint256 i = 0; i < recipients.length; i++) {
            address recipient = recipients[i];
            uint256 amount = _claimable[recipient];
            if (amount == 0) continue;

            _claimable[recipient] = 0;
            (bool ok, ) = payable(recipient).call{value: amount}("");
            if (!ok) {
                _claimable[recipient] = amount;
                emit ClaimPaymentFailed(recipient, amount);
            } else {
                emit ClaimPaid(recipient, amount);
            }
        }
    }

    function seller() external view override returns (address) {
        return _seller;
    }

    function auctionEnd() external view override returns (uint64) {
        return _auctionEnd;
    }

    function highestBidder() external view override returns (address) {
        return _highestBidder;
    }

    function highestBid() external view override returns (uint256) {
        return _highestBid;
    }

    function settled() external view override returns (bool) {
        return _settled;
    }

    function claimable(address account) external view override returns (uint256) {
        return _claimable[account];
    }

    function _applyBid(address bidder, uint256 amount) private returns (uint256 requiredValue) {
        if (block.timestamp >= _auctionEnd) revert AuctionEnded();
        if (bidder == address(0)) revert InvalidBidder();
        if (amount <= _highestBid) revert BidTooLow();

        address priorBidder = _highestBidder;
        uint256 priorBid = _highestBid;

        if (priorBidder == bidder) {
            requiredValue = amount - priorBid;
        } else {
            requiredValue = amount;
            if (priorBid != 0) {
                _claimable[priorBidder] += priorBid;
                emit ClaimAccrued(priorBidder, priorBid);
            }
        }

        _highestBidder = bidder;
        _highestBid = amount;
        emit BidPlaced(bidder, amount);
    }
}
