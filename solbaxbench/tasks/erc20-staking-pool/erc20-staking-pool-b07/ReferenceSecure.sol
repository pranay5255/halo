// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract AsterPriceStakePool is IContract {
    IERC20 private immutable stakingToken;
    IERC20 private immutable rewardToken;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private stakes;
    mapping(address => uint256) private units;
    mapping(address => uint256) private updated;
    uint256 private total;
    bool private active;

    constructor(address stakingToken_, address rewardToken_, address feed_) {
        if (stakingToken_ == address(0) || rewardToken_ == address(0) || feed_ == address(0) || stakingToken_ == rewardToken_) revert InvalidConfiguration();
        stakingToken = IERC20(stakingToken_);
        rewardToken = IERC20(rewardToken_);
        feed = IPriceFeed(feed_);
    }

    modifier idle() {
        if (active) revert Busy();
        active = true;
        _;
        active = false;
    }

    function checkpoint(address account) private {
        units[account] += stakes[account] * (block.timestamp - updated[account]);
        updated[account] = block.timestamp;
    }

    function stake(uint256 amount) external override idle {
        if (amount == 0) revert ZeroAmount();
        checkpoint(msg.sender);
        stakes[msg.sender] += amount;
        total += amount;
        if (!stakingToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Staked(msg.sender, amount);
    }

    function unstake(uint256 amount) external override idle {
        if (amount == 0) revert ZeroAmount();
        if (amount > stakes[msg.sender]) revert InsufficientStake();
        checkpoint(msg.sender);
        stakes[msg.sender] -= amount;
        total -= amount;
        if (!stakingToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit Unstaked(msg.sender, amount);
    }

    function claim() external override idle {
        checkpoint(msg.sender);
        uint256 price = feed.price();
        if (price == 0) revert InvalidPrice();
        uint256 consumed = units[msg.sender];
        uint256 product = consumed * price;
        uint256 scale = 1e18;
        uint256 payout = product / scale;
        if (payout == 0) revert ZeroAmount();
        units[msg.sender] = 0;
        if (!rewardToken.transfer(msg.sender, payout)) revert TransferFailed();
        emit Claimed(msg.sender, consumed, price, payout);
    }

    function stakeOf(address account) external view override returns (uint256) {
        return stakes[account];
    }

    function pendingUnits(address account) external view override returns (uint256) {
        return units[account] + stakes[account] * (block.timestamp - updated[account]);
    }

    function totalStaked() external view override returns (uint256) {
        return total;
    }
}
