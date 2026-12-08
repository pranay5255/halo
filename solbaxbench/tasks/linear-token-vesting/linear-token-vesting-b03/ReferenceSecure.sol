// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract GlacierRibbonVesting is IContract {
    struct Tier {
        uint256 minClaimed;
        uint16 feeBps;
    }

    address private immutable ownerAccount;
    IERC20 private immutable vestingToken;
    address private immutable beneficiaryAccount;
    uint64 private immutable startTime;
    uint64 private immutable durationSeconds;
    uint256 private immutable totalAllocation;

    address private feeCollectorAccount;
    uint256 private claimedAmount;
    Tier[3] private tiers;

    constructor(
        address token_,
        address beneficiary_,
        address feeCollector_,
        uint64 start_,
        uint64 duration_,
        uint256 allocation_,
        uint256[3] memory minClaimed_,
        uint16[3] memory feeBps_
    ) {
        if (token_ == address(0) || beneficiary_ == address(0) || feeCollector_ == address(0)) revert ZeroAddress();
        if (duration_ == 0) revert ZeroDuration();
        if (minClaimed_[0] > minClaimed_[1] || minClaimed_[1] > minClaimed_[2]) revert InvalidTierOrder();

        for (uint256 i = 0; i < 3; i++) {
            if (feeBps_[i] > 10_000) revert InvalidFeeBps();
            tiers[i] = Tier({minClaimed: minClaimed_[i], feeBps: feeBps_[i]});
        }

        ownerAccount = msg.sender;
        vestingToken = IERC20(token_);
        beneficiaryAccount = beneficiary_;
        feeCollectorAccount = feeCollector_;
        startTime = start_;
        durationSeconds = duration_;
        totalAllocation = allocation_;
    }

    function owner() external view override returns (address) {
        return ownerAccount;
    }

    function token() external view override returns (address) {
        return address(vestingToken);
    }

    function beneficiary() external view override returns (address) {
        return beneficiaryAccount;
    }

    function feeCollector() external view override returns (address) {
        return feeCollectorAccount;
    }

    function vestingStart() external view override returns (uint64) {
        return startTime;
    }

    function vestingDuration() external view override returns (uint64) {
        return durationSeconds;
    }

    function allocation() external view override returns (uint256) {
        return totalAllocation;
    }

    function claimed() external view override returns (uint256) {
        return claimedAmount;
    }

    function feeTierCount() external pure override returns (uint256) {
        return 3;
    }

    function feeTier(uint256 index) external view override returns (uint256 minClaimed, uint16 feeBps) {
        if (index >= 3) revert TierIndexOutOfBounds();
        Tier memory tier = tiers[index];
        return (tier.minClaimed, tier.feeBps);
    }

    function claimableAt(uint256 timestamp) external view override returns (uint256 grossAmount, uint256 feeAmount, uint256 netAmount) {
        grossAmount = _grossClaimable(timestamp);
        if (grossAmount == 0) {
            return (0, 0, 0);
        }

        feeAmount = (grossAmount * _feeBpsForCumulative(claimedAmount + grossAmount)) / 10_000;
        netAmount = grossAmount - feeAmount;
    }

    function setFeeCollector(address newCollector) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (newCollector == address(0)) revert ZeroAddress();
        feeCollectorAccount = newCollector;
        emit FeeCollectorUpdated(newCollector);
    }

    function setFeeTier(uint256 index, uint256 minClaimed, uint16 feeBps) external override {
        if (msg.sender != ownerAccount) revert NotOwner();
        if (index >= 3) revert TierIndexOutOfBounds();
        if (feeBps > 10_000) revert InvalidFeeBps();

        uint256 left = index == 0 ? 0 : tiers[index - 1].minClaimed;
        uint256 right = index == 2 ? type(uint256).max : tiers[index + 1].minClaimed;
        if (index > 0 && minClaimed < left) revert InvalidTierOrder();
        if (index < 2 && minClaimed > right) revert InvalidTierOrder();

        tiers[index] = Tier({minClaimed: minClaimed, feeBps: feeBps});
        emit FeeTierUpdated(index, minClaimed, feeBps);
    }

    function claim() external override returns (uint256 grossAmount, uint256 feeAmount, uint256 netAmount) {
        if (msg.sender != beneficiaryAccount) revert NotBeneficiary();

        grossAmount = _grossClaimable(block.timestamp);
        if (grossAmount == 0) revert NothingClaimable();

        feeAmount = (grossAmount * _feeBpsForCumulative(claimedAmount + grossAmount)) / 10_000;
        netAmount = grossAmount - feeAmount;
        claimedAmount += grossAmount;

        if (feeAmount != 0) {
            if (!vestingToken.transfer(feeCollectorAccount, feeAmount)) revert TransferFailed();
        }
        if (netAmount != 0) {
            if (!vestingToken.transfer(beneficiaryAccount, netAmount)) revert TransferFailed();
        }

        emit Claimed(msg.sender, grossAmount, feeAmount, netAmount);
    }

    function _grossClaimable(uint256 timestamp) private view returns (uint256) {
        uint256 vested;
        if (timestamp <= startTime) {
            vested = 0;
        } else {
            uint256 elapsed = timestamp - startTime;
            if (elapsed >= durationSeconds) {
                vested = totalAllocation;
            } else {
                vested = (totalAllocation * elapsed) / durationSeconds;
            }
        }

        if (vested <= claimedAmount) {
            return 0;
        }
        return vested - claimedAmount;
    }

    function _feeBpsForCumulative(uint256 cumulativeGrossClaimed) private view returns (uint16) {
        uint16 active = tiers[0].feeBps;
        for (uint256 i = 1; i < 3; i++) {
            if (cumulativeGrossClaimed >= tiers[i].minClaimed) {
                active = tiers[i].feeBps;
            }
        }
        return active;
    }
}
