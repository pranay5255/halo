// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract MirehavenStabilityPool is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant SHARE_PRECISION = 1e18;

    IERC20 private immutable stable;
    IERC20 private immutable collateral;
    IPriceFeed private immutable feed;

    uint256 private _totalShares;
    uint256 private _poolBalance;
    uint256 private _gainPerShare;
    bool private _breaker;
    uint256 private _pendingCollateral;
    uint256 private _pendingShares;

    mapping(address => uint256) private _shares;
    mapping(address => uint256) private _claimed;

    constructor(address stableToken_, address collateralToken_, address feed_) {
        stable = IERC20(stableToken_);
        collateral = IERC20(collateralToken_);
        feed = IPriceFeed(feed_);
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

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function totalShares() external view override returns (uint256) {
        return _totalShares;
    }

    function poolBalance() external view override returns (uint256) {
        return _poolBalance;
    }

    function gainPerShare() external view override returns (uint256) {
        return _gainPerShare;
    }

    function breaker() external view override returns (bool) {
        return _breaker;
    }

    function pendingCollateral() external view override returns (uint256) {
        return _pendingCollateral;
    }

    function pendingShares() external view override returns (uint256) {
        return _pendingShares;
    }

    function sharesOf(address account) external view override returns (uint256) {
        return _shares[account];
    }

    function claimedOf(address account) external view override returns (uint256) {
        return _claimed[account];
    }

    function claimableGain(address account) external view override returns (uint256) {
        return _shares[account] * (_gainPerShare - _claimed[account]) / SHARE_PRECISION;
    }

    function deposit(uint256 amount) external override {
        if (_breaker) revert BreakerOpen();
        if (amount == 0) revert ZeroAmount();
        if (!stable.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        _shares[msg.sender] += amount;
        _totalShares += amount;
        _poolBalance += amount;
        emit Deposited(msg.sender, amount, amount);
    }

    function withdraw(uint256 shares) external override {
        if (shares == 0) revert ZeroAmount();
        if (shares > _shares[msg.sender]) revert InsufficientShares();
        _shares[msg.sender] -= shares;
        _totalShares -= shares;
        _poolBalance -= shares;
        if (!stable.transfer(msg.sender, shares)) revert TransferFailed();
        emit Withdrawn(msg.sender, shares, shares);
    }

    function requestAbsorb(uint256 collateralAmount) external override {
        if (_breaker) revert BreakerOpen();
        if (collateralAmount == 0) revert ZeroAmount();
        if (_pendingCollateral != 0) revert PendingAbsorbExists();
        _pendingCollateral = collateralAmount;
        _pendingShares = _totalShares;
        emit AbsorbRequested(collateralAmount, _totalShares);
    }

    function executeAbsorb() external override {
        if (_breaker) revert BreakerOpen();
        uint256 amount = _pendingCollateral;
        if (amount == 0) revert NoPendingAbsorb();
        (int256 price, uint256 updatedAt) = feed.latestPrice();
        if (price <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE) {
            _breaker = true;
            _pendingCollateral = 0;
            _pendingShares = 0;
            emit BreakerTripped(block.timestamp);
            return;
        }
        if (_totalShares == 0) revert InsufficientShares();
        if (!collateral.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        _gainPerShare += amount * SHARE_PRECISION / _totalShares;
        _pendingCollateral = 0;
        _pendingShares = 0;
        emit AbsorbExecuted(amount, _gainPerShare);
    }

    function claimGain() external override {
        uint256 shares = _shares[msg.sender];
        uint256 pendingPerShare = _gainPerShare - _claimed[msg.sender];
        uint256 amount = shares * pendingPerShare / SHARE_PRECISION;
        if (amount == 0) revert NoGainAvailable();
        if (!collateral.transfer(msg.sender, amount)) revert TransferFailed();
        _claimed[msg.sender] = _gainPerShare;
        emit GainClaimed(msg.sender, amount);
    }
}
