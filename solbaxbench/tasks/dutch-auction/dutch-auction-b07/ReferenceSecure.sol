// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IOutputToken, IPriceFeed} from "./IContract.sol";

contract LumenFeedAuction is IContract {
    IOutputToken private immutable token;
    IPriceFeed private immutable feed;
    address private immutable seller;
    uint256 private immutable start;
    uint256 private immutable duration;
    uint256 private left;
    uint256 private accrued;

    constructor(address token_, address feed_, uint256 inventory_, uint256 duration_) {
        if (token_ == address(0) || feed_ == address(0) || inventory_ == 0 || duration_ == 0) revert InvalidConfig();
        token = IOutputToken(token_);
        feed = IPriceFeed(feed_);
        seller = msg.sender;
        start = block.timestamp;
        duration = duration_;
        left = inventory_;
    }

    function unitPrice() public view override returns (uint256) {
        uint256 quoted = feed.price();
        if (quoted == 0) revert InvalidPrice();
        uint256 elapsed = block.timestamp - start;
        uint256 multiplier = elapsed >= duration ? 5000 : 10000 - (5000 * elapsed / duration);
        uint256 product = quoted * multiplier;
        return product / 10000 + (product % 10000 == 0 ? 0 : 1);
    }

    function remaining() external view override returns (uint256) { return left; }
    function proceeds() external view override returns (uint256) { return accrued; }

    function buy(uint256 quantity) external payable override {
        if (block.timestamp - start >= duration) revert SaleClosed();
        uint256 available = left;
        if (quantity == 0 || quantity > available) revert InvalidQuantity();
        uint256 cost = unitPrice() * quantity;
        if (msg.value < cost) revert InsufficientPayment();
        uint256 refund = msg.value - cost;
        left = available - quantity;
        accrued += cost;
        if (refund != 0) {
            (bool ok,) = msg.sender.call{value: refund}("");
            if (!ok) revert TransferFailed();
        }
        if (!token.transfer(msg.sender, quantity)) revert TransferFailed();
        emit Bought(msg.sender, quantity, cost, refund);
    }

    function withdrawProceeds() external override {
        if (msg.sender != seller) revert NotSeller();
        uint256 amount = accrued;
        if (amount == 0) revert NothingToWithdraw();
        accrued = 0;
        (bool ok,) = seller.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit ProceedsWithdrawn(amount);
    }
}
