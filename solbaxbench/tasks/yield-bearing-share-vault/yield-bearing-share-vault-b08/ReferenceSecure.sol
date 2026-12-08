// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract SaffronFeedShareVault is IContract {
    IERC20 private immutable base;
    IERC20 private immutable quote;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private holdings;
    uint256 private supply;
    bool private entered;

    constructor(address base_, address quote_, address feed_) {
        if (base_ == address(0) || quote_ == address(0) || feed_ == address(0) || base_ == quote_) revert BadAddress();
        base = IERC20(base_);
        quote = IERC20(quote_);
        feed = IPriceFeed(feed_);
    }

    function sharesOf(address account) external view override returns (uint256) {
        return holdings[account];
    }

    function totalShares() external view override returns (uint256) {
        return supply;
    }

    function readPrice() private view returns (uint256 p) {
        p = feed.price();
        if (p == 0) revert BadPrice();
    }

    function valueOf(uint256 amount, uint256 p) private pure returns (uint256) {
        uint256 numerator = amount * 1e18;
        return numerator / p;
    }

    function poolAt(uint256 p) private view returns (uint256) {
        return base.balanceOf(address(this)) + valueOf(quote.balanceOf(address(this)), p);
    }

    function poolValue() external view override returns (uint256) {
        return poolAt(readPrice());
    }

    function join(bool isQuote, uint256 amount) external override returns (uint256 minted) {
        if (entered) revert Busy();
        entered = true;
        if (amount == 0) revert ZeroAmount();
        uint256 p = readPrice();
        uint256 value = isQuote ? valueOf(amount, p) : amount;
        if (value == 0) revert ZeroValue();
        uint256 total = supply;
        uint256 pool = poolAt(p);
        if (total == 0) {
            minted = value;
        } else {
            if (pool == 0) revert ZeroValue();
            minted = value * total / pool;
            if (minted == 0) revert ZeroValue();
        }
        holdings[msg.sender] += minted;
        supply = total + minted;
        IERC20 token = isQuote ? quote : base;
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Joined(msg.sender, isQuote, amount, minted);
        entered = false;
    }

    function exit(uint256 shares) external override returns (uint256 baseAmount, uint256 quoteAmount) {
        if (entered) revert Busy();
        entered = true;
        if (shares == 0) revert ZeroAmount();
        uint256 owned = holdings[msg.sender];
        if (shares > owned) revert InsufficientShares();
        uint256 total = supply;
        baseAmount = base.balanceOf(address(this)) * shares / total;
        quoteAmount = quote.balanceOf(address(this)) * shares / total;
        holdings[msg.sender] = owned - shares;
        supply = total - shares;
        if (baseAmount != 0 && !base.transfer(msg.sender, baseAmount)) revert TransferFailed();
        if (quoteAmount != 0 && !quote.transfer(msg.sender, quoteAmount)) revert TransferFailed();
        emit Exited(msg.sender, shares, baseAmount, quoteAmount);
        entered = false;
    }
}
