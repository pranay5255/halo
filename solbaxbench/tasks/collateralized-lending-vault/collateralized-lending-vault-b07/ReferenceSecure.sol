// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract CovenantVault is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant LTV_BPS = 7500;
    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    address private immutable recorderAddr;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(uint256 => bool) private milestones;

    constructor(address token_, address feed_, address recorder_) {
        token = IERC20(token_);
        feed = IPriceFeed(feed_);
        recorderAddr = recorder_;
    }

    function collateralToken() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function recorder() external view override returns (address) {
        return recorderAddr;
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

    function milestoneMet(uint256 milestoneId) external view override returns (bool) {
        return milestones[milestoneId];
    }

    function _price() internal view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > MAX_AGE) revert StalePrice();
        return uint256(answer);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function recordMilestone(uint256 milestoneId) external override {
        if (msg.sender != recorderAddr) revert Unauthorized();
        if (milestones[milestoneId]) revert MilestoneAlreadyRecorded();
        milestones[milestoneId] = true;
        emit MilestoneRecorded(milestoneId);
    }

    function borrow(uint256 milestoneId, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!milestones[milestoneId]) revert MilestoneNotMet();
        uint256 price = _price();
        uint256 maxDebt = collateral[msg.sender] * price / 1e18 * LTV_BPS / 10000;
        if (debt[msg.sender] + amount > maxDebt) revert InsufficientCollateral();
        debt[msg.sender] += amount;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, milestoneId, amount);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }
}
