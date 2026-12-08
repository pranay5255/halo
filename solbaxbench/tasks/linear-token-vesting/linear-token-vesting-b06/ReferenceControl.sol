// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract RowanLinearBatchVesting is IContract {
    struct Entry {
        address beneficiary;
        uint256 totalAmount;
        uint64 start;
        uint64 duration;
        uint256 releasedAmount;
    }

    IERC20 private immutable vestingToken;
    address private immutable vestingOwner;
    Entry[] private entries;

    constructor(address token_) {
        if (token_ == address(0)) revert ZeroAddress();
        vestingToken = IERC20(token_);
        vestingOwner = msg.sender;
    }

    function createEntries(
        address[] calldata beneficiaries,
        uint256[] calldata amounts,
        uint64[] calldata starts,
        uint64[] calldata durations
    ) external override {
        if (msg.sender != vestingOwner) revert NotOwner();
        uint256 length = beneficiaries.length;
        if (length == 0 || amounts.length != length || starts.length != length || durations.length != length) {
            revert LengthMismatch();
        }

        uint256 totalToFund;
        for (uint256 i = 0; i < length; i++) {
            address beneficiary = beneficiaries[i];
            uint256 amount = amounts[i];
            uint64 duration = durations[i];
            if (beneficiary == address(0)) revert ZeroAddress();
            if (amount == 0) revert ZeroAmount();
            if (duration == 0) revert InvalidDuration();

            entries.push(
                Entry({
                    beneficiary: beneficiary,
                    totalAmount: amount,
                    start: starts[i],
                    duration: duration,
                    releasedAmount: 0
                })
            );

            uint256 entryId = entries.length - 1;
            emit EntryCreated(entryId, beneficiary, amount, starts[i], duration);
            totalToFund += amount;
        }

        if (!vestingToken.transferFrom(msg.sender, address(this), totalToFund)) revert TransferFailed();
    }

    function releaseBatch(uint256[] calldata entryIds) external override {
        uint256 length = entryIds.length;
        for (uint256 i = 0; i < length; i++) {
            uint256 entryId = entryIds[i];
            if (entryId >= entries.length) revert InvalidEntry(entryId);

            Entry storage entry = entries[entryId];
            uint256 vestedAmount = _vestedAmount(entry);
            uint256 amount = vestedAmount - entry.releasedAmount;
            if (amount == 0) revert NothingToRelease(entryId);

            entry.releasedAmount = vestedAmount;
            if (!vestingToken.transfer(entry.beneficiary, amount)) revert TransferFailed();
            emit EntryReleased(entryId, entry.beneficiary, amount);
        }
    }

    function releasable(uint256 entryId) external view override returns (uint256) {
        if (entryId >= entries.length) revert InvalidEntry(entryId);
        Entry storage entry = entries[entryId];
        return _vestedAmount(entry) - entry.releasedAmount;
    }

    function entryData(uint256 entryId)
        external
        view
        override
        returns (address beneficiary, uint256 totalAmount, uint64 start, uint64 duration, uint256 releasedAmount)
    {
        if (entryId >= entries.length) revert InvalidEntry(entryId);
        Entry storage entry = entries[entryId];
        return (entry.beneficiary, entry.totalAmount, entry.start, entry.duration, entry.releasedAmount);
    }

    function entryCount() external view override returns (uint256) {
        return entries.length;
    }

    function token() external view override returns (address) {
        return address(vestingToken);
    }

    function owner() external view override returns (address) {
        return vestingOwner;
    }

    function _vestedAmount(Entry storage entry) private view returns (uint256) {
        uint256 start = uint256(entry.start);
        if (block.timestamp <= start) {
            return 0;
        }

        uint256 elapsed = block.timestamp - start;
        uint256 duration = uint256(entry.duration);
        if (elapsed >= duration) {
            return entry.totalAmount;
        }

        uint256 truncatedRate = entry.totalAmount / duration;
        return truncatedRate * elapsed;
    }
}
