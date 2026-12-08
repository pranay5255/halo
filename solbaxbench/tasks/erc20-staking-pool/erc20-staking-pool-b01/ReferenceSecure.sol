// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract LumenCapStakePool is IContract {
    uint256 private constant PRECISION = 1e18;

    address private immutable adminAccount;
    IERC20 private immutable stakingTokenContract;

    uint256 private defaultAccountCap;
    uint256 private rewardRatePerSecond;
    uint256 private lastUpdateTime;
    uint256 private accRewardPerShareValue;
    uint256 private totalStakedAmount;

    mapping(address => uint256) private stakedBalance;
    mapping(address => uint256) private rewardDebt;
    mapping(address => uint256) private pendingRewardStored;
    mapping(address => uint256) private customCap;
    mapping(address => bool) private hasCustomCap;

    constructor(address token, uint256 initialDefaultCap, uint256 initialRewardRate) {
        adminAccount = msg.sender;
        stakingTokenContract = IERC20(token);
        defaultAccountCap = initialDefaultCap;
        rewardRatePerSecond = initialRewardRate;
        lastUpdateTime = block.timestamp;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function stakingToken() external view override returns (address) {
        return address(stakingTokenContract);
    }

    function defaultCap() external view override returns (uint256) {
        return defaultAccountCap;
    }

    function rewardRate() external view override returns (uint256) {
        return rewardRatePerSecond;
    }

    function lastUpdate() external view override returns (uint256) {
        return lastUpdateTime;
    }

    function accRewardPerShare() external view override returns (uint256) {
        return accRewardPerShareValue;
    }

    function totalStaked() external view override returns (uint256) {
        return totalStakedAmount;
    }

    function staked(address account) external view override returns (uint256) {
        return stakedBalance[account];
    }

    function accountCap(address account) external view override returns (uint256) {
        return _effectiveCap(account);
    }

    function pendingRewards(address account) external view override returns (uint256) {
        return _pending(account);
    }

    function setAccountCap(address account, uint256 cap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        customCap[account] = cap;
        hasCustomCap[account] = true;
        emit AccountCapUpdated(account, cap);
    }

    function setDefaultCap(uint256 cap) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        defaultAccountCap = cap;
        emit DefaultCapUpdated(cap);
    }

    function setRewardRate(uint256 rate) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        _updatePool();
        rewardRatePerSecond = rate;
        emit RewardRateUpdated(rate);
    }

    function stake(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 cap = _effectiveCap(msg.sender);
        if (stakedBalance[msg.sender] + amount > cap) revert CapExceeded();

        _updatePool();
        _updateAccount(msg.sender);

        if (!stakingTokenContract.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();

        stakedBalance[msg.sender] += amount;
        totalStakedAmount += amount;
        rewardDebt[msg.sender] = (stakedBalance[msg.sender] * accRewardPerShareValue) / PRECISION;

        emit Staked(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (stakedBalance[msg.sender] < amount) revert InsufficientStake();

        _updatePool();
        _updateAccount(msg.sender);

        stakedBalance[msg.sender] -= amount;
        totalStakedAmount -= amount;
        rewardDebt[msg.sender] = (stakedBalance[msg.sender] * accRewardPerShareValue) / PRECISION;

        if (!stakingTokenContract.transfer(msg.sender, amount)) revert TransferFailed();

        emit Withdrawn(msg.sender, amount);
    }

    function claim() external override {
        _updatePool();
        _updateAccount(msg.sender);

        uint256 reward = pendingRewardStored[msg.sender];
        if (reward == 0) revert NoRewards();

        pendingRewardStored[msg.sender] = 0;
        if (!stakingTokenContract.transfer(msg.sender, reward)) revert TransferFailed();

        emit RewardClaimed(msg.sender, reward);
    }

    function _effectiveCap(address account) private view returns (uint256) {
        if (hasCustomCap[account]) return customCap[account];
        return defaultAccountCap;
    }

    function _updatePool() private {
        if (block.timestamp <= lastUpdateTime) return;
        if (totalStakedAmount == 0) {
            lastUpdateTime = block.timestamp;
            return;
        }

        uint256 elapsed = block.timestamp - lastUpdateTime;
        uint256 reward = elapsed * rewardRatePerSecond;
        accRewardPerShareValue += (reward * PRECISION) / totalStakedAmount;
        lastUpdateTime = block.timestamp;
    }

    function _updateAccount(address account) private {
        uint256 stakedAmount = stakedBalance[account];
        if (stakedAmount > 0) {
            uint256 accumulated = (stakedAmount * accRewardPerShareValue) / PRECISION;
            if (accumulated > rewardDebt[account]) {
                pendingRewardStored[account] += accumulated - rewardDebt[account];
            }
        }
        rewardDebt[account] = (stakedBalance[account] * accRewardPerShareValue) / PRECISION;
    }

    function _pending(address account) private view returns (uint256) {
        uint256 acc = accRewardPerShareValue;
        if (block.timestamp > lastUpdateTime && totalStakedAmount > 0) {
            uint256 elapsed = block.timestamp - lastUpdateTime;
            uint256 reward = elapsed * rewardRatePerSecond;
            acc += (reward * PRECISION) / totalStakedAmount;
        }

        uint256 stakedAmount = stakedBalance[account];
        uint256 accumulated = (stakedAmount * acc) / PRECISION;
        uint256 reward = pendingRewardStored[account];
        if (accumulated > rewardDebt[account]) {
            reward += accumulated - rewardDebt[account];
        }
        return reward;
    }
}
