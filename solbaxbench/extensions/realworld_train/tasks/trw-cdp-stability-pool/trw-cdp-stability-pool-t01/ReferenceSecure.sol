// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract SableCappedStabilityPool is IContract {
    struct Position {
        uint256 amount;
        uint256 marker;
        uint256 unclaimed;
    }

    uint256 private constant SCALE = 1e18;
    uint256 private constant MAX_PRICE_AGE = 1 hours;

    IERC20 private immutable stable;
    IERC20 private immutable collateral;
    IPriceFeed private immutable feed;
    uint256 private immutable cap;

    mapping(address => Position) private positions;
    uint256 private pooled;
    uint256 private collateralPerDeposit;

    constructor(address stableToken_, address collateralToken_, address feed_, uint256 accountCap_) {
        stable = IERC20(stableToken_);
        collateral = IERC20(collateralToken_);
        feed = IPriceFeed(feed_);
        cap = accountCap_;
    }

    function stableToken() external view override returns (address) {
        return address(stable);
    }

    function collateralToken() external view override returns (address) {
        return address(collateral);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function accountCap() external view override returns (uint256) {
        return cap;
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_PRICE_AGE;
    }

    function totalDeposits() external view override returns (uint256) {
        return pooled;
    }

    function depositOf(address account) external view override returns (uint256) {
        return positions[account].amount;
    }

    function pendingCollateral(address account) external view override returns (uint256) {
        Position storage position = positions[account];
        uint256 accrued = position.amount * (collateralPerDeposit - position.marker) / SCALE;
        return position.unclaimed + accrued;
    }

    function _currentPrice() private view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_PRICE_AGE) {
            revert StalePrice();
        }
        return uint256(answer);
    }

    function _preserveGain(address account) private {
        Position storage position = positions[account];
        uint256 accrued = position.amount * (collateralPerDeposit - position.marker) / SCALE;
        position.unclaimed += accrued;
        position.marker = collateralPerDeposit;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (positions[msg.sender].amount + amount > cap) revert CapExceeded();
        if (!stable.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();

        _preserveGain(msg.sender);
        positions[msg.sender].amount += amount;
        pooled += amount;
        emit Deposited(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage position = positions[msg.sender];
        if (amount > position.amount) revert InsufficientDeposit();

        _preserveGain(msg.sender);
        position.amount -= amount;
        pooled -= amount;
        if (!stable.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function absorbLiquidation(uint256 debtAmount, uint256 collateralAmount) external override {
        if (debtAmount == 0 || collateralAmount == 0) revert ZeroAmount();
        if (pooled == 0) revert EmptyPool();

        uint256 price = _currentPrice();
        if (collateralAmount * price / SCALE < debtAmount) revert InsufficientCoverage();

        uint256 increase = collateralAmount * SCALE / pooled;
        if (increase == 0) revert DistributionTooSmall();
        if (!collateral.transferFrom(msg.sender, address(this), collateralAmount)) {
            revert TransferFailed();
        }

        collateralPerDeposit += increase;
        emit LiquidationAbsorbed(msg.sender, debtAmount, collateralAmount, price);
    }

    function claimCollateral() external override {
        _preserveGain(msg.sender);
        Position storage position = positions[msg.sender];
        uint256 amount = position.unclaimed;
        if (amount == 0) revert NoCollateralGain();

        position.unclaimed = 0;
        if (!collateral.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralClaimed(msg.sender, amount);
    }
}
