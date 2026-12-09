// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MarlinRangeFeeLedger is IContract {
    uint256 private constant Q = 2 ** 96;

    struct PositionData {
        uint128 liquidity;
        uint128 feeGrowthInsideLast;
        uint256 tokensOwed;
        address owner;
        uint256 rangeId;
    }

    struct PendingData {
        uint128 insideSnapshot;
        uint64 cursorSnapshot;
        bool active;
    }

    uint256 private globalGrowth;
    mapping(uint256 => uint128) private insideGrowth;
    mapping(uint256 => uint128) private rangeLiq;
    mapping(uint256 => PositionData) private positions;
    mapping(uint256 => PendingData) private pending;
    mapping(address => uint256) private collected;
    uint64 private cursor;

    function createRange(uint256 rangeId, uint128 liquidity) external override {
        if (liquidity == 0) revert ZeroAmount();
        if (rangeLiq[rangeId] != 0) revert RangeExists();
        rangeLiq[rangeId] = liquidity;
        emit RangeCreated(rangeId, liquidity);
    }

    function grow(uint256 rangeId, uint256 feeAmount) external override {
        uint128 liq = rangeLiq[rangeId];
        if (liq == 0) revert NoSuchRange();
        if (feeAmount == 0) revert ZeroAmount();
        uint256 liq256 = uint256(liq);
        uint256 scaled = feeAmount * Q;
        uint256 growth = scaled / liq256;
        uint256 next = uint256(insideGrowth[rangeId]) + growth;
        if (next > uint256(type(uint128).max)) revert AccumulatorOverflow();
        globalGrowth += growth;
        insideGrowth[rangeId] = uint128(next);
        cursor += 1;
        emit FeesAccrued(rangeId, growth, cursor);
    }

    function openPosition(uint256 positionId, uint256 rangeId, uint128 liquidity) external override {
        if (liquidity == 0) revert ZeroAmount();
        if (positions[positionId].owner != address(0)) revert PositionExists();
        if (rangeLiq[rangeId] == 0) revert NoSuchRange();
        positions[positionId] = PositionData({
            liquidity: liquidity,
            feeGrowthInsideLast: insideGrowth[rangeId],
            tokensOwed: 0,
            owner: msg.sender,
            rangeId: rangeId
        });
        emit PositionOpened(positionId, rangeId, liquidity);
    }

    function requestSettle(uint256 positionId) external override {
        PositionData storage p = positions[positionId];
        if (p.owner == address(0)) revert NoSuchPosition();
        if (pending[positionId].active) revert SettlementPending();
        uint128 snapshot = insideGrowth[p.rangeId];
        pending[positionId] = PendingData({insideSnapshot: snapshot, cursorSnapshot: cursor, active: true});
        emit SettlementRequested(positionId, snapshot);
    }

    function executeSettle(uint256 positionId) external override {
        PendingData storage pend = pending[positionId];
        if (!pend.active) revert NoPendingRequest();
        PositionData storage p = positions[positionId];
        uint256 snap = uint256(pend.insideSnapshot);
        uint256 last = uint256(p.feeGrowthInsideLast);
        if (snap < last) revert StaleCheckpoint();
        uint256 grown = snap - last;
        uint256 fees = (uint256(p.liquidity) * grown) / Q;
        p.tokensOwed += fees;
        p.feeGrowthInsideLast = pend.insideSnapshot;
        delete pending[positionId];
        emit FeesSettled(positionId, fees);
    }

    function collect(uint256 positionId) external override {
        PositionData storage p = positions[positionId];
        if (p.owner == address(0)) revert NoSuchPosition();
        if (msg.sender != p.owner) revert NotOwner();
        uint256 amount = p.tokensOwed;
        if (amount == 0) revert ZeroOwed();
        p.tokensOwed = 0;
        collected[msg.sender] += amount;
        emit FeesCollected(positionId, msg.sender, amount);
    }

    function feeGrowthGlobal() external view override returns (uint256) {
        return globalGrowth;
    }

    function feeGrowthInsideOf(uint256 rangeId) external view override returns (uint256) {
        return uint256(insideGrowth[rangeId]);
    }

    function rangeLiquidity(uint256 rangeId) external view override returns (uint128) {
        return rangeLiq[rangeId];
    }

    function positionLiquidity(uint256 positionId) external view override returns (uint128) {
        return positions[positionId].liquidity;
    }

    function positionCheckpoint(uint256 positionId) external view override returns (uint128) {
        return positions[positionId].feeGrowthInsideLast;
    }

    function tokensOwedOf(uint256 positionId) external view override returns (uint256) {
        return positions[positionId].tokensOwed;
    }

    function balanceCollected(address account) external view override returns (uint256) {
        return collected[account];
    }

    function tickCursor() external view override returns (uint64) {
        return cursor;
    }

    function pendingOf(uint256 positionId) external view override returns (uint128 insideSnapshot, uint64 cursorSnapshot, bool active) {
        PendingData storage pend = pending[positionId];
        return (pend.insideSnapshot, pend.cursorSnapshot, pend.active);
    }
}
