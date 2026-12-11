// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract LichenRangeFeeLedger is IContract {
    uint256 private constant FEE_SCALE = 1e18;
    uint256 private constant ACCOUNT_CAP = 1_000_000;

    struct Position {
        uint256 liquidity;
        uint128 feeDebt;
        uint256 feeCredit;
    }

    uint128 private growthInside;
    mapping(address => Position) private positions;
    address private immutable reporter;

    constructor(address growthReporter_) {
        reporter = growthReporter_;
    }

    function reportFeeGrowth(uint256 delta) external override {
        if (msg.sender != reporter) revert OnlyGrowthReporter();
        if (delta == 0) revert ZeroAmount();
        uint256 next = uint256(growthInside) + delta;
        if (next > uint256(type(uint128).max)) revert FeeGrowthOverflow();
        growthInside = uint128(next);
        emit FeeGrowthReported(delta, next);
    }

    function increaseLiquidity(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage position = positions[msg.sender];
        if (amount > ACCOUNT_CAP - position.liquidity) revert AccountCapExceeded();
        uint256 settled = _settle(msg.sender);
        position.liquidity += amount;
        emit LiquidityIncreased(msg.sender, amount, position.liquidity, settled);
    }

    function decreaseLiquidity(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage position = positions[msg.sender];
        if (amount > position.liquidity) revert InsufficientLiquidity();
        uint256 settled = _settle(msg.sender);
        position.liquidity -= amount;
        emit LiquidityDecreased(msg.sender, amount, position.liquidity, settled);
    }

    function collectFees() external override returns (uint256 amount) {
        _settle(msg.sender);
        Position storage position = positions[msg.sender];
        amount = position.feeCredit;
        if (amount == 0) revert NoFees();
        position.feeCredit = 0;
        emit FeesCollected(msg.sender, amount);
    }

    function pendingFees(address account) external view override returns (uint256) {
        Position storage position = positions[account];
        return position.feeCredit + _accrued(position);
    }

    function positionOf(address account) external view override returns (uint256 liquidity, uint256 feeDebt, uint256 feeCredit) {
        Position storage position = positions[account];
        return (position.liquidity, position.feeDebt, position.feeCredit);
    }

    function feeGrowthInside() external view override returns (uint256) {
        return growthInside;
    }

    function liquidityCap() external pure override returns (uint256) {
        return ACCOUNT_CAP;
    }

    function growthReporter() external view override returns (address) {
        return reporter;
    }

    function _settle(address account) private returns (uint256 settled) {
        Position storage position = positions[account];
        settled = _accrued(position);
        position.feeCredit += settled;
        position.feeDebt = growthInside;
    }

    function _accrued(Position storage position) private view returns (uint256) {
        uint256 growthDelta = uint256(growthInside) - uint256(position.feeDebt);
        return growthDelta * position.liquidity / FEE_SCALE;
    }
}
