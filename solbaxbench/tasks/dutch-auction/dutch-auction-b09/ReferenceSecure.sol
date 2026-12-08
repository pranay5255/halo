// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract UmberShareLotSale is IContract {
    uint256 private immutable startTime;
    uint256 private immutable endTime;
    uint256 private immutable startRate;
    uint256 private immutable endRate;
    uint64 private immutable total;
    uint64 private remaining;
    mapping(address => uint64) private balances;

    constructor(uint256 startRate_, uint256 endRate_, uint64 duration_, uint64 totalShares_) {
        require(startRate_ > 0 && startRate_ <= endRate_, "bad rate");
        require(duration_ > 0, "bad duration");
        require(totalShares_ > 0, "bad total");
        startTime = block.timestamp;
        endTime = block.timestamp + duration_;
        startRate = startRate_;
        endRate = endRate_;
        total = totalShares_;
        remaining = totalShares_;
    }

    function conversionRate() public view override returns (uint256) {
        if (block.timestamp <= startTime) return startRate;
        if (block.timestamp >= endTime) return endRate;
        return startRate + ((endRate - startRate) * (block.timestamp - startTime)) / (endTime - startTime);
    }

    function isActive() external view override returns (bool) {
        return block.timestamp <= endTime;
    }

    function totalShares() external view override returns (uint64) {
        return total;
    }

    function remainingShares() external view override returns (uint64) {
        return remaining;
    }

    function sharesOf(address account) external view override returns (uint64) {
        return balances[account];
    }

    function saleEnd() external view override returns (uint256) {
        return endTime;
    }

    function buy() external payable override {
        if (block.timestamp > endTime) revert SaleInactive();
        uint256 rate = conversionRate();
        uint256 gross = (msg.value * rate) / 1e18;
        if (gross == 0) revert ZeroAmount();
        if (gross > type(uint64).max) revert ShareOverflow();
        uint64 shares = uint64(gross);
        uint64 left = remaining;
        if (shares > left) {
            uint64 minted = left;
            uint256 ethForMinted = (uint256(minted) * 1e18) / rate;
            uint256 refundAmount = msg.value - ethForMinted;
            remaining = 0;
            balances[msg.sender] += minted;
            emit Purchased(msg.sender, ethForMinted, minted, rate);
            if (refundAmount > 0) {
                (bool ok, ) = msg.sender.call{value: refundAmount}("");
                if (!ok) revert TransferFailed();
                emit Refunded(msg.sender, refundAmount);
            }
        } else {
            remaining = left - shares;
            balances[msg.sender] += shares;
            emit Purchased(msg.sender, msg.value, shares, rate);
        }
    }
}
