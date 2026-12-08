// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract LendingVault is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant LTV_BPS = 8000;
    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;

    constructor(address token_, address feed_) {
        token = IERC20(token_);
        feed = IPriceFeed(feed_);
    }

    function collateralToken() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function _price() internal view returns (uint256) {
        (int256 price, uint256 updatedAt) = feed.latestPrice();
        if (price <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE) {
            revert StalePrice();
        }
        return uint256(price);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 price = _price();
        uint256 maxDebt = collateral[msg.sender] * price / 1e18 * LTV_BPS / 10000;
        if (debt[msg.sender] + amount > maxDebt) revert InsufficientCollateral();
        debt[msg.sender] += amount;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 held = collateral[msg.sender];
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (debt[msg.sender] > 0) {
            uint256 price = _price();
            if (debt[msg.sender] > remaining * price / 1e18 * LTV_BPS / 10000) revert InsufficientCollateral();
        }
        collateral[msg.sender] = remaining;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }
}
