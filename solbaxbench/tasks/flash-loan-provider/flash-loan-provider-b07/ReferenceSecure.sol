// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed, IFlashCallback} from "./IContract.sol";

contract CobaltCurrentLender is IContract {
    IERC20 private immutable loanToken;
    IERC20 private immutable repaymentToken;
    IPriceFeed private immutable feed;
    bool private active;

    constructor(address loan_, address repayment_, address feed_) {
        if (loan_ == address(0) || repayment_ == address(0) || feed_ == address(0) || loan_ == repayment_) revert InvalidAddress();
        loanToken = IERC20(loan_);
        repaymentToken = IERC20(repayment_);
        feed = IPriceFeed(feed_);
    }

    function quote(uint256 amount) external view override returns (uint256) {
        return calculate(amount);
    }

    function calculate(uint256 amount) private view returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        uint256 p = feed.price();
        if (p == 0) revert InvalidPrice();
        uint256 base = amount * p / 1e18;
        if (base == 0) revert InvalidPrice();
        uint256 fee = base / 100 + (base % 100 == 0 ? 0 : 1);
        return base + fee;
    }

    function flashConvert(uint256 amount) external override {
        if (active) revert Busy();
        active = true;
        uint256 due = calculate(amount);
        if (loanToken.balanceOf(address(this)) < amount) revert InsufficientLiquidity();
        uint256 beforeBalance = repaymentToken.balanceOf(address(this));
        if (!loanToken.transfer(msg.sender, amount)) revert TransferFailed();
        IFlashCallback(msg.sender).onFlashConvert(amount, due);
        uint256 afterBalance = repaymentToken.balanceOf(address(this));
        if (afterBalance < beforeBalance || afterBalance - beforeBalance < due) revert Underpaid();
        active = false;
        emit ConvertedLoan(msg.sender, amount, due);
    }
}
