// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IPriceFeed} from "./IContract.sol";

contract UmberLotSale is IContract {
    uint256 private immutable startPrice;
    uint256 private immutable endPrice;
    uint256 private immutable duration;
    uint256 private immutable totalLots;
    uint256 private immutable startTime;
    IPriceFeed private immutable feed;
    uint256 private sold;

    constructor(
        uint256 startPrice_,
        uint256 endPrice_,
        uint256 duration_,
        uint256 totalLots_,
        IPriceFeed feed_
    ) {
        if (duration_ == 0) revert InvalidDuration();
        if (startPrice_ < endPrice_) revert InvalidPrices();
        if (totalLots_ == 0) revert ZeroInventory();
        startPrice = startPrice_;
        endPrice = endPrice_;
        duration = duration_;
        totalLots = totalLots_;
        feed = feed_;
        startTime = block.timestamp;
    }

    function buy(uint256 lots) external payable override {
        if (lots == 0) revert ZeroLots();
        uint256 remaining = totalLots - sold;
        if (lots > remaining) revert InsufficientInventory(lots, remaining);
        uint256 rate = feed.latestRate();
        if (rate == 0) revert ZeroRate();
        uint256 tokenValue = _currentPrice() * lots;
        uint256 required = (tokenValue * rate + 1e18 - 1) / 1e18;
        if (msg.value < required) revert InsufficientPayment(required, msg.value);
        sold += lots;
        uint256 refund = msg.value - required;
        if (refund > 0) {
            (bool ok, ) = msg.sender.call{value: refund}("");
            if (!ok) revert RefundFailed();
        }
        emit LotPurchased(msg.sender, lots, tokenValue, required, refund);
    }

    function currentPrice() external view override returns (uint256) {
        return _currentPrice();
    }

    function remainingLots() external view override returns (uint256) {
        return totalLots - sold;
    }

    function lotsSold() external view override returns (uint256) {
        return sold;
    }

    function priceFeed() external view override returns (IPriceFeed) {
        return feed;
    }

    function _currentPrice() private view returns (uint256) {
        if (block.timestamp <= startTime) return startPrice;
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed >= duration) return endPrice;
        return startPrice - (startPrice - endPrice) * elapsed / duration;
    }
}
