// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken} from "./IContract.sol";

contract TundraHookPool is IContract {
    address private immutable adminAddr;
    address private operatorAddr;
    IHookToken private immutable tokenAddr;
    bool private pausedFlag;
    mapping(address => uint256) private balances;
    uint256 private total;

    constructor(address admin_, address operator_, address token_) {
        if (admin_ == address(0) || operator_ == address(0) || token_ == address(0)) revert InvalidAddress();
        adminAddr = admin_;
        operatorAddr = operator_;
        tokenAddr = IHookToken(token_);
    }

    function supply(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pausedFlag) revert PoolPaused();
        balances[msg.sender] += amount;
        total += amount;
        bool ok = tokenAddr.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        emit Supplied(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pausedFlag) revert PoolPaused();
        uint256 balance = balances[msg.sender];
        if (amount > balance) revert InsufficientBalance();
        bool ok = tokenAddr.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        balances[msg.sender] = balance - amount;
        total -= amount;
        emit Withdrawn(msg.sender, amount);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalDeposited() external view override returns (uint256) {
        return total;
    }

    function setOperator(address newOperator) external override {
        if (msg.sender != adminAddr) revert NotAdmin();
        if (newOperator == address(0)) revert InvalidAddress();
        emit OperatorSet(operatorAddr, newOperator);
        operatorAddr = newOperator;
    }

    function setPaused(bool pause) external override {
        if (msg.sender != operatorAddr) revert NotOperator();
        pausedFlag = pause;
        emit PauseSet(pause);
    }

    function admin() external view override returns (address) {
        return adminAddr;
    }

    function operator() external view override returns (address) {
        return operatorAddr;
    }

    function token() external view override returns (address) {
        return address(tokenAddr);
    }

    function paused() external view override returns (bool) {
        return pausedFlag;
    }

    function tokensReceived(
        address,
        address,
        address,
        uint256,
        bytes calldata,
        bytes calldata
    ) external override {
        if (msg.sender != address(tokenAddr)) revert NotToken();
    }
}
