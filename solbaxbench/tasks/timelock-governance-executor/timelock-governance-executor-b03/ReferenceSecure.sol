// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BanyanDelayCouncil is IContract {
    struct Tier {
        bool configured;
        uint256 minVolume;
        uint256 feeBps;
    }

    struct Operation {
        bool exists;
        bool executed;
        uint256 tierId;
        uint256 minVolume;
        uint256 feeBps;
        uint256 executeAfter;
    }

    address private immutable adminAccount;
    uint256 private immutable waitDelay;
    uint256 private nextId;
    mapping(uint256 => Tier) private tiers;
    mapping(uint256 => Operation) private operations;

    constructor(uint256 delay_) {
        adminAccount = msg.sender;
        waitDelay = delay_;
        nextId = 1;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function delaySeconds() external view override returns (uint256) {
        return waitDelay;
    }

    function nextOperationId() external view override returns (uint256) {
        return nextId;
    }

    function getTier(uint256 tierId) external view override returns (bool configured, uint256 minVolume, uint256 feeBps) {
        Tier storage tier = tiers[tierId];
        return (tier.configured, tier.minVolume, tier.feeBps);
    }

    function getScheduledChange(uint256 operationId)
        external
        view
        override
        returns (
            bool exists,
            bool executed,
            uint256 tierId,
            uint256 minVolume,
            uint256 feeBps,
            uint256 executeAfter
        )
    {
        Operation storage op = operations[operationId];
        return (op.exists, op.executed, op.tierId, op.minVolume, op.feeBps, op.executeAfter);
    }

    function quoteFee(uint256 volume) external view override returns (uint256) {
        uint256 selectedBps = 0;
        for (uint256 i = 1; i < nextId; i++) {
            Tier storage tier = tiers[i];
            if (tier.configured && volume >= tier.minVolume) {
                selectedBps = tier.feeBps;
            }
        }
        return (volume * selectedBps) / 10_000;
    }

    function scheduleTierChange(uint256 tierId, uint256 minVolume, uint256 feeBps)
        external
        override
        returns (uint256 operationId)
    {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (tierId == 0) revert InvalidTier();
        if (feeBps > 10_000) revert FeeTooHigh();

        operationId = nextId;
        nextId = operationId + 1;

        operations[operationId] = Operation({
            exists: true,
            executed: false,
            tierId: tierId,
            minVolume: minVolume,
            feeBps: feeBps,
            executeAfter: block.timestamp + waitDelay
        });

        emit TierChangeScheduled(operationId, tierId, minVolume, feeBps, block.timestamp + waitDelay);
    }

    function cancelTierChange(uint256 operationId) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        Operation storage op = operations[operationId];
        if (!op.exists || op.executed) revert UnknownOperation();
        delete operations[operationId];
        emit TierChangeCanceled(operationId);
    }

    function executeTierChange(uint256 operationId) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        Operation storage op = operations[operationId];
        if (!op.exists || op.executed) revert UnknownOperation();
        if (block.timestamp < op.executeAfter) revert TooEarly();

        tiers[op.tierId] = Tier({configured: true, minVolume: op.minVolume, feeBps: op.feeBps});
        op.executed = true;

        emit TierChangeExecuted(operationId, op.tierId);
        emit TierConfigured(op.tierId, op.minVolume, op.feeBps);
    }
}
