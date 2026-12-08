// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract FennelSpotDesk is IContract {
    uint256 private constant MAX_REQUEST_AGE = 30 minutes;
    uint256 private constant MAX_DEVIATION_BPS = 300;
    uint256 private constant LTV_BPS = 8000;
    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(address => uint256) private pendAmount;
    mapping(address => uint256) private pendPrice;
    mapping(address => uint256) private pendAt;

    constructor(address token_, address feed_) {
        token = IERC20(token_);
        feed = IPriceFeed(feed_);
    }

    function collateralToken() external view override returns (address) {
        return address(token);
    }

    function pool() external view override returns (address) {
        return address(feed);
    }

    function maxRequestAge() external view override returns (uint256) {
        return MAX_REQUEST_AGE;
    }

    function maxPriceDeviationBps() external view override returns (uint256) {
        return MAX_DEVIATION_BPS;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function pendingAmount(address account) external view override returns (uint256) {
        return pendAmount[account];
    }

    function pendingPrice(address account) external view override returns (uint256) {
        return pendPrice[account];
    }

    function pendingAt(address account) external view override returns (uint256) {
        return pendAt[account];
    }

    function _spotPrice() internal view returns (uint256) {
        (uint256 price, ) = feed.latestPrice();
        if (price == 0) revert InvalidReserves();
        return price;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function requestBorrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pendAmount[msg.sender] != 0) revert PendingRequestExists();
        uint256 price = _spotPrice();
        pendAmount[msg.sender] = amount;
        pendPrice[msg.sender] = price;
        pendAt[msg.sender] = block.timestamp;
        emit BorrowRequested(msg.sender, amount, price, block.timestamp);
    }

    function executeBorrow() external override {
        uint256 amount = pendAmount[msg.sender];
        if (amount == 0) revert NoPendingRequest();
        uint256 recorded = pendPrice[msg.sender];
        uint256 at = pendAt[msg.sender];
        if (block.timestamp - at > MAX_REQUEST_AGE) revert RequestExpired();
        uint256 fresh = _spotPrice();
        uint256 diff = fresh > recorded ? fresh - recorded : recorded - fresh;
        if (diff * 10000 > recorded * MAX_DEVIATION_BPS) revert PriceMoved();
        uint256 maxDebt = collateral[msg.sender] * fresh / 1e18 * LTV_BPS / 10000;
        if (debt[msg.sender] + amount > maxDebt) revert InsufficientCollateral();
        pendAmount[msg.sender] = 0;
        pendPrice[msg.sender] = 0;
        pendAt[msg.sender] = 0;
        debt[msg.sender] += amount;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit BorrowExecuted(msg.sender, amount, fresh);
    }

    function cancelRequest() external override {
        if (pendAmount[msg.sender] == 0) revert NoPendingRequest();
        pendAmount[msg.sender] = 0;
        pendPrice[msg.sender] = 0;
        pendAt[msg.sender] = 0;
        emit RequestCancelled(msg.sender);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 held = collateral[msg.sender];
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (debt[msg.sender] > 0) {
            uint256 price = _spotPrice();
            if (debt[msg.sender] > remaining * price / 1e18 * LTV_BPS / 10000) revert InsufficientCollateral();
        }
        collateral[msg.sender] = remaining;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }
}
