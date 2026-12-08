// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowBatchStakePool is IContract {
    struct Entry {
        uint256 amount;
        uint256 startedAt;
        uint256 lastClaimedAt;
        bool active;
    }

    IERC20 private immutable token;
    uint256 private immutable rate;
    mapping(address => Entry[]) private entries;

    constructor(address token_, uint256 rewardRatePerSecond_) {
        token = IERC20(token_);
        rate = rewardRatePerSecond_;
    }

    function stakeBatch(uint256[] calldata amounts) external override {
        uint256 length = amounts.length;
        if (length == 0) revert EmptyBatch();

        uint256 totalAmount;
        for (uint256 i = 0; i < length; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) revert ZeroAmount();
            totalAmount += amount;
        }

        if (!token.transferFrom(msg.sender, address(this), totalAmount)) {
            revert TokenTransferFailed();
        }

        uint256 ts = block.timestamp;
        for (uint256 i = 0; i < length; i++) {
            entries[msg.sender].push(Entry({amount: amounts[i], startedAt: ts, lastClaimedAt: ts, active: true}));
        }

        emit BatchStaked(msg.sender, length, totalAmount);
    }

    function claimBatch(uint256[] calldata entryIds) external override {
        uint256 length = entryIds.length;
        if (length == 0) revert EmptyBatch();

        Entry[] storage userEntries = entries[msg.sender];
        uint256 rewardTotal;
        uint256 ts = block.timestamp;

        for (uint256 i = 0; i < length; i++) {
            uint256 id = entryIds[i];
            if (id >= userEntries.length) revert InvalidEntry();
            Entry storage entry = userEntries[id];
            if (!entry.active) revert InactiveEntry();

            rewardTotal += _accrued(entry, ts);
            entry.lastClaimedAt = ts;
        }

        if (rewardTotal != 0) {
            if (!token.transfer(msg.sender, rewardTotal)) {
                revert TokenTransferFailed();
            }
        }

        emit RewardsClaimed(msg.sender, rewardTotal);
    }

    function exitBatch(uint256[] calldata entryIds) external override {
        uint256 length = entryIds.length;
        if (length == 0) revert EmptyBatch();

        Entry[] storage userEntries = entries[msg.sender];
        uint256 principalTotal;
        uint256 rewardTotal;
        uint256 ts = block.timestamp;

        for (uint256 i = 0; i < length; i++) {
            uint256 id = entryIds[i];
            if (id >= userEntries.length) revert InvalidEntry();
            Entry storage entry = userEntries[id];
            if (!entry.active) revert InactiveEntry();

            principalTotal += entry.amount;
            rewardTotal += _accrued(entry, ts);
            entry.amount = 0;
            entry.lastClaimedAt = ts;
            entry.active = false;
        }

        if (!token.transfer(msg.sender, principalTotal + rewardTotal)) {
            revert TokenTransferFailed();
        }

        emit BatchExited(msg.sender, length, principalTotal, rewardTotal);
    }

    function pendingReward(address account, uint256 entryId) external view override returns (uint256) {
        Entry[] storage userEntries = entries[account];
        if (entryId >= userEntries.length) revert InvalidEntry();
        Entry storage entry = userEntries[entryId];
        if (!entry.active) {
            return 0;
        }
        return _accrued(entry, block.timestamp);
    }

    function entryCount(address account) external view override returns (uint256) {
        return entries[account].length;
    }

    function getEntry(address account, uint256 entryId) external view override returns (uint256 amount, uint256 startedAt, uint256 lastClaimedAt, bool active) {
        Entry[] storage userEntries = entries[account];
        if (entryId >= userEntries.length) revert InvalidEntry();
        Entry storage entry = userEntries[entryId];
        return (entry.amount, entry.startedAt, entry.lastClaimedAt, entry.active);
    }

    function stakingToken() external view override returns (address) {
        return address(token);
    }

    function rewardRatePerSecond() external view override returns (uint256) {
        return rate;
    }

    function _accrued(Entry storage entry, uint256 ts) private view returns (uint256) {
        return (entry.amount * rate * (ts - entry.lastClaimedAt)) / 1e18;
    }
}
