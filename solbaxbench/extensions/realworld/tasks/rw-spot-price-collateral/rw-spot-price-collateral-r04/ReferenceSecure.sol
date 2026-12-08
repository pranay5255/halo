// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPool, IPriceFeed} from "./IContract.sol";

contract FathomCollateralDesk is IContract {
    uint256 private constant DELAY = 30 minutes;
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant LTV_BPS = 8000;
    uint256 private constant MAX_DEV_BPS = 500;

    IERC20 private immutable collateralTokenAddr;
    IERC20 private immutable loanTokenAddr;
    IPool private immutable poolAddr;
    IPriceFeed private immutable feedAddr;

    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;

    struct Pending {
        uint256 amount;
        uint256 requestedAt;
        uint256 requestedPrice;
        bool active;
    }

    mapping(address => Pending) private pending;

    constructor(address collateralToken_, address loanToken_, address pool_, address feed_) {
        collateralTokenAddr = IERC20(collateralToken_);
        loanTokenAddr = IERC20(loanToken_);
        poolAddr = IPool(pool_);
        feedAddr = IPriceFeed(feed_);
    }

    function collateralToken() external view override returns (address) {
        return address(collateralTokenAddr);
    }

    function loanToken() external view override returns (address) {
        return address(loanTokenAddr);
    }

    function pool() external view override returns (address) {
        return address(poolAddr);
    }

    function priceFeed() external view override returns (address) {
        return address(feedAddr);
    }

    function timelockDelay() external view override returns (uint256) {
        return DELAY;
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function ltvBps() external view override returns (uint256) {
        return LTV_BPS;
    }

    function maxPriceDeviationBps() external view override returns (uint256) {
        return MAX_DEV_BPS;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function pendingBorrow(address account) external view override returns (uint256 amount, uint256 requestedAt, uint256 requestedPrice, bool active) {
        Pending storage p = pending[account];
        return (p.amount, p.requestedAt, p.requestedPrice, p.active);
    }

    function _price() private view returns (uint256) {
        (uint80 roundId, int256 answer, , uint256 updatedAt, uint80 answeredInRound) = feedAddr.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE || answeredInRound < roundId) {
            revert StalePrice();
        }
        return uint256(answer);
    }

    function _maxDebt(uint256 collateralAmount, uint256 price) private pure returns (uint256) {
        return collateralAmount * price / 1e18 * LTV_BPS / 10000;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!collateralTokenAddr.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function requestBorrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pending[msg.sender].active) revert RequestAlreadyPending();
        uint256 price = _price();
        pending[msg.sender] = Pending({amount: amount, requestedAt: block.timestamp, requestedPrice: price, active: true});
        emit BorrowRequested(msg.sender, amount, price);
    }

    function cancelBorrow() external override {
        if (!pending[msg.sender].active) revert NoPendingBorrow();
        delete pending[msg.sender];
        emit BorrowCancelled(msg.sender);
    }

    function executeBorrow() external override {
        Pending storage p = pending[msg.sender];
        if (!p.active) revert NoPendingBorrow();
        if (block.timestamp < p.requestedAt + DELAY) revert RequestNotReady();
        uint256 price = _price();
        uint256 upper = p.requestedPrice * (10000 + MAX_DEV_BPS) / 10000;
        uint256 lower = p.requestedPrice * (10000 - MAX_DEV_BPS) / 10000;
        if (price > upper || price < lower) revert PriceDeviationTooHigh();
        if (debt[msg.sender] + p.amount > _maxDebt(collateral[msg.sender], price)) revert InsufficientCollateral();
        debt[msg.sender] += p.amount;
        p.active = false;
        if (!loanTokenAddr.transfer(msg.sender, p.amount)) revert TransferFailed();
        emit BorrowExecuted(msg.sender, p.amount, price);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!loanTokenAddr.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 held = collateral[msg.sender];
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (debt[msg.sender] > 0) {
            uint256 price = _price();
            if (debt[msg.sender] > _maxDebt(remaining, price)) revert InsufficientCollateral();
        }
        collateral[msg.sender] = remaining;
        if (!collateralTokenAddr.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }
}
