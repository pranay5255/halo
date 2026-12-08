// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract FlintExchangeWrapper is IContract {
    IERC20 private immutable depositToken;
    IERC20 private immutable payoutToken;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private balances;
    uint256 private total;
    bool private entered;

    constructor(address depositToken_, address payoutToken_, address feed_) {
        if (depositToken_ == address(0) || payoutToken_ == address(0) || feed_ == address(0) || depositToken_ == payoutToken_) revert InvalidConfiguration();
        depositToken = IERC20(depositToken_);
        payoutToken = IERC20(payoutToken_);
        feed = IPriceFeed(feed_);
    }

    modifier guarded() {
        if (entered) revert Busy();
        entered = true;
        _;
        entered = false;
    }

    function wrap(uint256 amount) external override guarded {
        if (amount == 0) revert ZeroAmount();
        uint256 p = feed.price();
        if (p == 0) revert InvalidPrice();
        uint256 beforeBalance = depositToken.balanceOf(address(this));
        if (!depositToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 afterBalance = depositToken.balanceOf(address(this));
        if (afterBalance < beforeBalance) revert InvalidBalance();
        uint256 received = afterBalance - beforeBalance;
        uint256 units = received * p / 1e18;
        if (received == 0 || units == 0) revert ZeroAmount();
        balances[msg.sender] += units;
        total += units;
        emit Wrapped(msg.sender, amount, received, p, units);
    }

    function redeem(uint256 units) external override guarded {
        if (units == 0) revert ZeroAmount();
        if (units > balances[msg.sender]) revert InsufficientUnits();
        balances[msg.sender] -= units;
        total -= units;
        if (!payoutToken.transfer(msg.sender, units)) revert TransferFailed();
        emit Redeemed(msg.sender, units);
    }

    function unitsOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalUnits() external view override returns (uint256) {
        return total;
    }
}
