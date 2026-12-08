// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "./IContract.sol";

contract KestrelTimelockCollectibleRewards is IContract {
    IERC721 private immutable collectible;
    IERC20 private immutable reward;
    uint256 private immutable rate;
    uint256 private immutable delay;

    uint256 private pool;
    uint256 private stakedCount;
    mapping(uint256 => address) private stakers;
    mapping(uint256 => uint256) private lastAccruedAt;
    mapping(uint256 => uint256) private accrued;
    mapping(uint256 => uint256) private unlockAt;

    constructor(address nft_, address rewardToken_, uint256 rewardRate_, uint256 timelockDelay_) {
        if (nft_ == address(0) || rewardToken_ == address(0)) revert ZeroAddress();
        if (timelockDelay_ == 0) revert InvalidDelay();
        collectible = IERC721(nft_);
        reward = IERC20(rewardToken_);
        rate = rewardRate_;
        delay = timelockDelay_;
    }

    function nft() external view override returns (address) {
        return address(collectible);
    }

    function rewardToken() external view override returns (address) {
        return address(reward);
    }

    function rewardRate() external view override returns (uint256) {
        return rate;
    }

    function timelockDelay() external view override returns (uint256) {
        return delay;
    }

    function rewardPool() external view override returns (uint256) {
        return pool;
    }

    function totalStaked() external view override returns (uint256) {
        return stakedCount;
    }

    function stakerOf(uint256 tokenId) external view override returns (address) {
        return stakers[tokenId];
    }

    function accruedRewards(uint256 tokenId) external view override returns (uint256) {
        uint256 pending = accrued[tokenId];
        address staker = stakers[tokenId];
        if (staker != address(0)) {
            pending += rate * (block.timestamp - lastAccruedAt[tokenId]);
        }
        return pending;
    }

    function unlockTime(uint256 tokenId) external view override returns (uint256) {
        return unlockAt[tokenId];
    }

    function fundRewards(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 before = reward.balanceOf(address(this));
        if (!reward.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = reward.balanceOf(address(this)) - before;
        pool += received;
        emit RewardsFunded(msg.sender, amount, received);
    }

    function stake(uint256 tokenId) external override {
        if (stakers[tokenId] != address(0)) revert AlreadyStaked();
        if (collectible.ownerOf(tokenId) != msg.sender) revert NotOwner();
        collectible.transferFrom(msg.sender, address(this), tokenId);
        stakers[tokenId] = msg.sender;
        lastAccruedAt[tokenId] = block.timestamp;
        stakedCount += 1;
        emit Staked(msg.sender, tokenId);
    }

    function requestUnstake(uint256 tokenId) external override {
        if (stakers[tokenId] != msg.sender) revert NotStaker();
        if (unlockAt[tokenId] != 0) revert RequestExists();
        _accrue(tokenId);
        uint256 unlock = block.timestamp + delay;
        unlockAt[tokenId] = unlock;
        emit UnstakeRequested(msg.sender, tokenId, unlock);
    }

    function executeUnstake(uint256 tokenId) external override {
        if (stakers[tokenId] != msg.sender) revert NotStaker();
        uint256 unlock = unlockAt[tokenId];
        if (unlock == 0) revert NoRequest();
        if (block.timestamp < unlock) revert TimelockActive();
        _accrue(tokenId);
        uint256 rewardAmount = accrued[tokenId];
        if (rewardAmount > pool) revert InsufficientRewards();
        pool -= rewardAmount;
        accrued[tokenId] = 0;
        delete unlockAt[tokenId];
        delete lastAccruedAt[tokenId];
        delete stakers[tokenId];
        stakedCount -= 1;
        collectible.transferFrom(address(this), msg.sender, tokenId);
        if (rewardAmount > 0) {
            if (!reward.transfer(msg.sender, rewardAmount)) revert TransferFailed();
        }
        emit UnstakeExecuted(msg.sender, tokenId, rewardAmount);
    }

    function _accrue(uint256 tokenId) private {
        address staker = stakers[tokenId];
        if (staker == address(0)) return;
        uint256 elapsed = block.timestamp - lastAccruedAt[tokenId];
        if (elapsed > 0) {
            accrued[tokenId] += rate * elapsed;
            lastAccruedAt[tokenId] = block.timestamp;
        }
    }
}
