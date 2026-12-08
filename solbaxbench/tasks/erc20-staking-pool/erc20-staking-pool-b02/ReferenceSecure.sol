// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MeadowExitStaking is IContract {
    struct Account {
        uint256 active;
        uint256 accrued;
        uint256 updatedAt;
        uint256 pending;
        uint256 readyAt;
    }

    IERC20 private immutable asset;
    mapping(address => Account) private accounts;

    constructor(address token_) {
        if (token_.code.length == 0) revert InvalidToken();
        asset = IERC20(token_);
    }

    function checkpoint(Account storage a) private {
        if (a.active != 0) {
            a.accrued += a.active * (block.timestamp - a.updatedAt) / 1 days;
        }
        a.updatedAt = block.timestamp;
    }

    function stake(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Account storage a = accounts[msg.sender];
        checkpoint(a);
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        a.active += amount;
        emit Staked(msg.sender, amount);
    }

    function requestExit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Account storage a = accounts[msg.sender];
        if (a.pending != 0) revert PendingExit();
        if (amount > a.active) revert InsufficientStake();
        checkpoint(a);
        a.active -= amount;
        a.pending = amount;
        a.readyAt = block.timestamp + 1 days;
        emit ExitRequested(msg.sender, amount, a.readyAt);
    }

    function executeExit() external override {
        Account storage a = accounts[msg.sender];
        uint256 amount = a.pending;
        if (amount == 0) revert NoExit();
        if (block.timestamp < a.readyAt) revert NotReady();
        a.pending = 0;
        a.readyAt = 0;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit ExitExecuted(msg.sender, amount);
    }

    function claimReward() external override {
        Account storage a = accounts[msg.sender];
        checkpoint(a);
        uint256 amount = a.accrued;
        if (amount == 0) revert ZeroAmount();
        a.accrued = 0;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit RewardClaimed(msg.sender, amount);
    }

    function stakeOf(address account) external view override returns (uint256) {
        return accounts[account].active;
    }

    function exitOf(address account) external view override returns (uint256 amount, uint256 readyAt) {
        Account storage a = accounts[account];
        return (a.pending, a.readyAt);
    }

    function rewardOf(address account) external view override returns (uint256) {
        Account storage a = accounts[account];
        if (a.active == 0) return a.accrued;
        return a.accrued + a.active * (block.timestamp - a.updatedAt) / 1 days;
    }

    function token() external view override returns (address) {
        return address(asset);
    }
}
