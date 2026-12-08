// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IERC721} from "./IContract.sol";

contract OakleafBatchCollectibleRewards is IContract {
    IERC721 private immutable collectible;
    IERC20 private immutable rewardToken;
    uint256 private immutable ratePerSecond;

    mapping(uint256 => address) private tokenStaker;
    mapping(uint256 => uint256) private tokenAccrualTimestamp;
    mapping(address => uint256) private bankedClaimable;
    uint256 private stakedCount;

    constructor(address collectible_, address rewardToken_, uint256 rewardRatePerSecond_) {
        collectible = IERC721(collectible_);
        rewardToken = IERC20(rewardToken_);
        ratePerSecond = rewardRatePerSecond_;
    }

    function stakeBatch(uint256[] calldata tokenIds) external override {
        uint256 length = tokenIds.length;
        if (length == 0) revert EmptyArray();

        uint256 currentTime = block.timestamp;
        for (uint256 i = 0; i < length; ++i) {
            uint256 tokenId = tokenIds[i];
            if (tokenStaker[tokenId] != address(0)) revert AlreadyStaked(tokenId);
            collectible.transferFrom(msg.sender, address(this), tokenId);
            tokenStaker[tokenId] = msg.sender;
            tokenAccrualTimestamp[tokenId] = currentTime;
            emit Staked(msg.sender, tokenId);
        }

        stakedCount += length;
    }

    function unstakeBatch(uint256[] calldata tokenIds) external override {
        uint256 length = tokenIds.length;
        if (length == 0) revert EmptyArray();

        uint256 currentTime = block.timestamp;
        uint256 addedToBank;
        for (uint256 i = 0; i < length; ++i) {
            uint256 tokenId = tokenIds[i];
            address staker = tokenStaker[tokenId];
            if (staker != msg.sender) revert NotTokenStaker(tokenId);

            uint256 reward = (currentTime - tokenAccrualTimestamp[tokenId]) * ratePerSecond;
            addedToBank += reward;

            delete tokenStaker[tokenId];
            delete tokenAccrualTimestamp[tokenId];
            collectible.transferFrom(address(this), msg.sender, tokenId);
            emit Unstaked(msg.sender, tokenId, reward);
        }

        bankedClaimable[msg.sender] += addedToBank;
        stakedCount -= length;
    }

    function claimBatch(uint256[] calldata tokenIds) external override {
        uint256 length = tokenIds.length;
        if (length == 0) revert EmptyArray();

        uint256 currentTime = block.timestamp;
        uint256 totalAmount = bankedClaimable[msg.sender];
        for (uint256 i = 0; i < length; ++i) {
            uint256 tokenId = tokenIds[i];
            if (tokenStaker[tokenId] != msg.sender) revert NotTokenStaker(tokenId);

            totalAmount += (currentTime - tokenAccrualTimestamp[tokenId]) * ratePerSecond;
            tokenAccrualTimestamp[tokenId] = currentTime;
        }

        if (totalAmount == 0) revert ZeroAmount();
        bankedClaimable[msg.sender] = 0;
        bool ok = rewardToken.transfer(msg.sender, totalAmount);
        if (!ok) revert RewardTransferFailed();
        emit RewardsClaimed(msg.sender, totalAmount, length);
    }

    function claimStoredRewards() external override {
        uint256 amount = bankedClaimable[msg.sender];
        if (amount == 0) revert ZeroAmount();

        bankedClaimable[msg.sender] = 0;
        bool ok = rewardToken.transfer(msg.sender, amount);
        if (!ok) revert RewardTransferFailed();
        emit RewardsClaimed(msg.sender, amount, 0);
    }

    function fundRewards(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        bool ok = rewardToken.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert RewardTransferFailed();
        emit RewardFunding(msg.sender, amount);
    }

    function pendingRewards(address account, uint256[] calldata tokenIds) external view override returns (uint256) {
        uint256 totalAmount = bankedClaimable[account];
        uint256 currentTime = block.timestamp;
        uint256 length = tokenIds.length;
        for (uint256 i = 0; i < length; ++i) {
            uint256 tokenId = tokenIds[i];
            if (tokenStaker[tokenId] == account) {
                totalAmount += (currentTime - tokenAccrualTimestamp[tokenId]) * ratePerSecond;
            }
        }
        return totalAmount;
    }

    function stakerOf(uint256 tokenId) external view override returns (address) {
        return tokenStaker[tokenId];
    }

    function accrualTimestamp(uint256 tokenId) external view override returns (uint256) {
        return tokenAccrualTimestamp[tokenId];
    }

    function storedClaimable(address account) external view override returns (uint256) {
        return bankedClaimable[account];
    }

    function totalStaked() external view override returns (uint256) {
        return stakedCount;
    }

    function rewardRatePerSecond() external view override returns (uint256) {
        return ratePerSecond;
    }
}
