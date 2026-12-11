// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BrinepoolOutcomeVault is IContract {
    IERC20 private immutable collateralToken;
    uint256 private immutable closesAt;

    bool private isSettled;
    uint8 private resolvedOutcome;
    uint256 private totalWinning;
    uint256 private totalLosing;
    mapping(uint8 => uint256) private pools;
    mapping(uint8 => mapping(address => uint256)) private stakes;
    mapping(address => uint256) private pending;

    constructor(address collateral_, uint256 duration_) {
        if (collateral_ == address(0)) revert ZeroAddress();
        if (duration_ == 0) revert InvalidDuration();
        collateralToken = IERC20(collateral_);
        closesAt = block.timestamp + duration_;
    }

    function collateral() external view override returns (address) {
        return address(collateralToken);
    }

    function closeTime() external view override returns (uint256) {
        return closesAt;
    }

    function settled() external view override returns (bool) {
        return isSettled;
    }

    function winningOutcome() external view override returns (uint8) {
        return resolvedOutcome;
    }

    function stakeOf(uint8 outcome, address account) external view override returns (uint256) {
        return stakes[outcome][account];
    }

    function poolOf(uint8 outcome) external view override returns (uint256) {
        return pools[outcome];
    }

    function pendingOf(address account) external view override returns (uint256) {
        return pending[account];
    }

    function stake(uint8 outcome, uint256 amount) external override {
        if (block.timestamp >= closesAt) revert NotOpen();
        if (isSettled) revert NotOpen();
        if (outcome > 1) revert InvalidOutcome();
        if (amount == 0) revert ZeroAmount();
        if (!collateralToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        stakes[outcome][msg.sender] += amount;
        pools[outcome] += amount;
        emit Staked(msg.sender, outcome, amount);
    }

    function settle() external override {
        if (block.timestamp < closesAt) revert NotClosed();
        if (isSettled) revert AlreadySettled();
        uint256 first = pools[0];
        uint256 second = pools[1];
        if (first == 0 && second == 0) revert NothingStaked();
        uint8 resolved;
        if (first > second) {
            resolved = 0;
        } else if (second > first) {
            resolved = 1;
        } else {
            resolved = uint8((block.timestamp + block.number + uint256(block.prevrandao)) & 1);
        }
        isSettled = true;
        resolvedOutcome = resolved;
        totalWinning = pools[resolved];
        totalLosing = pools[resolved == 0 ? 1 : 0];
        emit Settled(resolved, totalWinning, totalLosing);
    }

    function requestRedeem(uint256 shares) external override {
        if (!isSettled) revert NotSettled();
        if (shares == 0) revert ZeroAmount();
        uint256 held = stakes[resolvedOutcome][msg.sender];
        if (shares > held) revert InsufficientShares();
        uint256 payout = shares * (totalWinning + totalLosing) / totalWinning;
        stakes[resolvedOutcome][msg.sender] = held - shares;
        pending[msg.sender] += payout;
        emit RedeemRequested(msg.sender, shares, payout);
    }

    function executeRedeem() external override {
        uint256 amount = pending[msg.sender];
        if (amount == 0) revert NothingPending();
        pending[msg.sender] = 0;
        if (!collateralToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit RedeemExecuted(msg.sender, amount);
    }
}
