// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken} from "./IContract.sol";

contract TansyHookPool is IContract {
    IHookToken private immutable _token;
    mapping(address => uint256) private _balances;
    mapping(address => uint256) private _pending;

    constructor(IHookToken token_) {
        _token = token_;
    }

    function token() external view override returns (IHookToken) {
        return _token;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!_token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        _balances[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function requestWithdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = _balances[msg.sender];
        if (amount > balance) revert InsufficientBalance();
        _balances[msg.sender] = balance - amount;
        _pending[msg.sender] += amount;
        emit WithdrawalRequested(msg.sender, amount);
    }

    function executeWithdraw() external override {
        uint256 amount = _pending[msg.sender];
        if (amount == 0) revert NoPendingWithdrawal();
        if (!_token.transfer(msg.sender, amount)) revert TransferFailed();
        _pending[msg.sender] = 0;
        emit WithdrawalExecuted(msg.sender, amount);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return _balances[account];
    }

    function pendingOf(address account) external view override returns (uint256) {
        return _pending[account];
    }
}
