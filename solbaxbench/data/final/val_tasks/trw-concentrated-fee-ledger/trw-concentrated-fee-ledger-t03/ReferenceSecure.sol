// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CobaltRangeFeeLedger is IContract {
    struct Range {
        uint64 lowerTick;
        uint64 upperTick;
        uint256 liquidity;
        uint128 feeGrowthInside;
        bool exists;
    }

    struct Position {
        uint256 liquidity;
        uint128 feeGrowthInsideLast;
    }

    uint256 private constant Q64 = 1 << 64;
    uint256 private constant FEE_DENOMINATOR = 10_000;
    uint256 private constant TIER_ONE_VOLUME = 1_000_000;
    uint256 private constant TIER_TWO_VOLUME = 5_000_000;

    address private collectorAddress;
    uint256 private rangeCounter;
    uint256 private activeRange;
    uint64 private cursorTick;
    uint256 private globalFeeGrowthValue;
    uint256 private lifetimeVolume;
    uint256 private feesReceived;
    uint256 private feesPaid;
    uint256 private dustBalance;

    mapping(uint256 => Range) private ranges;
    mapping(uint256 => mapping(address => Position)) private positions;
    mapping(address => uint256) private feeLedger;

    constructor(address feeCollector_) {
        if (feeCollector_ == address(0)) revert ZeroAddress();
        collectorAddress = feeCollector_;
    }

    function registerRange(uint64 lowerTick, uint64 upperTick) external override returns (uint256 rangeId) {
        if (msg.sender != collectorAddress) revert OnlyCollector();
        if (lowerTick >= upperTick) revert InvalidRange();
        rangeCounter += 1;
        rangeId = rangeCounter;
        Range storage r = ranges[rangeId];
        r.lowerTick = lowerTick;
        r.upperTick = upperTick;
        r.exists = true;
        emit RangeRegistered(rangeId, lowerTick, upperTick);
    }

    function activateRange(uint256 rangeId, uint64 tick) external override {
        if (msg.sender != collectorAddress) revert OnlyCollector();
        Range storage r = _getRange(rangeId);
        if (tick < r.lowerTick || tick >= r.upperTick) revert TickOutsideRange();
        activeRange = rangeId;
        cursorTick = tick;
        emit RangeActivated(rangeId, tick);
    }

    function increaseLiquidity(uint256 rangeId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Range storage r = _getRange(rangeId);
        Position storage p = positions[rangeId][msg.sender];
        uint256 settled = _settle(rangeId, msg.sender);
        p.liquidity += amount;
        r.liquidity += amount;
        emit LiquidityIncreased(msg.sender, rangeId, amount, settled);
    }

    function decreaseLiquidity(uint256 rangeId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Range storage r = _getRange(rangeId);
        Position storage p = positions[rangeId][msg.sender];
        if (amount > p.liquidity) revert InsufficientLiquidity();
        uint256 settled = _settle(rangeId, msg.sender);
        p.liquidity -= amount;
        r.liquidity -= amount;
        emit LiquidityDecreased(msg.sender, rangeId, amount, settled);
    }

    function processVolume(uint256 volume) external payable override {
        if (volume == 0) revert ZeroAmount();
        uint256 rangeId = activeRange;
        if (rangeId == 0) revert NoActiveRange();
        Range storage r = ranges[rangeId];
        uint256 liquidity = r.liquidity;
        if (liquidity == 0) revert NoActiveLiquidity();

        uint256 expectedFee = _feeFor(volume, _feeBps());
        if (msg.value != expectedFee) revert IncorrectFee(expectedFee, msg.value);

        uint256 growthDelta = (expectedFee * Q64) / liquidity;
        uint256 distributed = (growthDelta * liquidity) / Q64;
        uint256 callDust = expectedFee - distributed;
        uint256 next = uint256(r.feeGrowthInside) + growthDelta;
        if (next > type(uint128).max) revert AccumulatorOverflow();
        r.feeGrowthInside = uint128(next);

        globalFeeGrowthValue += growthDelta;
        lifetimeVolume += volume;
        feesReceived += expectedFee;
        dustBalance += callDust;

        emit VolumeProcessed(msg.sender, rangeId, volume, expectedFee, growthDelta, callDust);
    }

    function collectFees() external override {
        uint256 amount = feeLedger[msg.sender];
        if (amount == 0) revert NothingToCollect();
        feeLedger[msg.sender] = 0;
        feesPaid += amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit FeesCollected(msg.sender, amount);
    }

    function sweepDust() external override {
        if (msg.sender != collectorAddress) revert OnlyCollector();
        uint256 amount = dustBalance;
        if (amount == 0) revert NothingToCollect();
        dustBalance = 0;
        feesPaid += amount;
        (bool ok, ) = collectorAddress.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit DustSwept(collectorAddress, amount);
    }

    function previewFee(uint256 volume) external view override returns (uint256) {
        return _feeFor(volume, _feeBps());
    }

    function currentFeeBps() external view override returns (uint256) {
        return _feeBps();
    }

    function pendingFees(uint256 rangeId, address account) external view override returns (uint256) {
        Range storage r = _getRange(rangeId);
        Position storage p = positions[rangeId][account];
        if (p.liquidity == 0) return 0;
        uint256 growthDelta = uint256(r.feeGrowthInside) - uint256(p.feeGrowthInsideLast);
        uint256 numerator = p.liquidity * growthDelta;
        return numerator / Q64;
    }

    function claimableFees(address account) external view override returns (uint256) {
        return feeLedger[account];
    }

    function rangeInfo(uint256 rangeId)
        external
        view
        override
        returns (uint64 lowerTick, uint64 upperTick, uint256 liquidity, uint256 feeGrowthInside)
    {
        Range storage r = _getRange(rangeId);
        return (r.lowerTick, r.upperTick, r.liquidity, uint256(r.feeGrowthInside));
    }

    function positionInfo(uint256 rangeId, address account)
        external
        view
        override
        returns (uint256 liquidity, uint256 feeGrowthInsideLast)
    {
        _getRange(rangeId);
        Position storage p = positions[rangeId][account];
        return (p.liquidity, uint256(p.feeGrowthInsideLast));
    }

    function rangeCount() external view override returns (uint256) {
        return rangeCounter;
    }

    function activeRangeId() external view override returns (uint256) {
        return activeRange;
    }

    function tickCursor() external view override returns (uint64) {
        return cursorTick;
    }

    function feeCollector() external view override returns (address) {
        return collectorAddress;
    }

    function globalFeeGrowth() external view override returns (uint256) {
        return globalFeeGrowthValue;
    }

    function totalVolume() external view override returns (uint256) {
        return lifetimeVolume;
    }

    function totalFeesReceived() external view override returns (uint256) {
        return feesReceived;
    }

    function totalFeesPaid() external view override returns (uint256) {
        return feesPaid;
    }

    function protocolDust() external view override returns (uint256) {
        return dustBalance;
    }

    function _getRange(uint256 rangeId) private view returns (Range storage r) {
        r = ranges[rangeId];
        if (!r.exists) revert UnknownRange();
    }

    function _settle(uint256 rangeId, address account) private returns (uint256 settled) {
        Range storage r = ranges[rangeId];
        Position storage p = positions[rangeId][account];
        uint256 current = uint256(r.feeGrowthInside);
        if (p.liquidity != 0) {
            uint256 growthDelta = current - uint256(p.feeGrowthInsideLast);
            uint256 numerator = p.liquidity * growthDelta;
            settled = numerator / Q64;
            if (settled != 0) feeLedger[account] += settled;
        }
        p.feeGrowthInsideLast = uint128(current);
    }

    function _feeBps() private view returns (uint256) {
        if (lifetimeVolume < TIER_ONE_VOLUME) return 40;
        if (lifetimeVolume < TIER_TWO_VOLUME) return 25;
        return 10;
    }

    function _feeFor(uint256 volume, uint256 bps) private pure returns (uint256) {
        if (volume == 0) return 0;
        uint256 product = volume * bps;
        return (product + FEE_DENOMINATOR - 1) / FEE_DENOMINATOR;
    }
}
