// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error RangeExists();
    error NoSuchRange();
    error PositionExists();
    error NoSuchPosition();
    error SettlementPending();
    error NoPendingRequest();
    error NotOwner();
    error ZeroOwed();
    error AccumulatorOverflow();
    error StaleCheckpoint();

    event RangeCreated(uint256 indexed rangeId, uint128 liquidity);
    event FeesAccrued(uint256 indexed rangeId, uint256 growth, uint64 cursor);
    event PositionOpened(uint256 indexed positionId, uint256 indexed rangeId, uint128 liquidity);
    event SettlementRequested(uint256 indexed positionId, uint128 insideSnapshot);
    event FeesSettled(uint256 indexed positionId, uint256 fees);
    event FeesCollected(uint256 indexed positionId, address indexed account, uint256 amount);

    function createRange(uint256 rangeId, uint128 liquidity) external;
    function grow(uint256 rangeId, uint256 feeAmount) external;
    function openPosition(uint256 positionId, uint256 rangeId, uint128 liquidity) external;
    function requestSettle(uint256 positionId) external;
    function executeSettle(uint256 positionId) external;
    function collect(uint256 positionId) external;
    function feeGrowthGlobal() external view returns (uint256);
    function feeGrowthInsideOf(uint256 rangeId) external view returns (uint256);
    function rangeLiquidity(uint256 rangeId) external view returns (uint128);
    function positionLiquidity(uint256 positionId) external view returns (uint128);
    function positionCheckpoint(uint256 positionId) external view returns (uint128);
    function tokensOwedOf(uint256 positionId) external view returns (uint256);
    function balanceCollected(address account) external view returns (uint256);
    function tickCursor() external view returns (uint64);
    function pendingOf(uint256 positionId) external view returns (uint128 insideSnapshot, uint64 cursorSnapshot, bool active);
}
