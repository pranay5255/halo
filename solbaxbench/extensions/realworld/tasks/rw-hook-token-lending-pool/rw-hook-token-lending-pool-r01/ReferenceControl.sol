// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookToken} from "./IContract.sol";

contract QuillstoneHookPool is IContract {
    IHookToken private immutable tokenImpl;
    uint256 private immutable cap;
    mapping(address => uint256) private balances;
    uint256 private total;

    constructor(IHookToken token_, uint256 perAccountCap_) {
        tokenImpl = token_;
        cap = perAccountCap_;
    }

    function supply(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 resulting = balances[msg.sender] + amount;
        if (resulting > cap) revert CapExceeded(resulting, cap);
        bool ok = tokenImpl.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        balances[msg.sender] = resulting;
        total += amount;
        emit Supplied(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = balances[msg.sender];
        if (amount > balance) revert InsufficientBalance();
        balances[msg.sender] = balance - amount;
        total -= amount;
        bool ok = tokenImpl.transfer(msg.sender, amount);
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalSupplied() external view override returns (uint256) {
        return total;
    }

    function perAccountCap() external view override returns (uint256) {
        return cap;
    }

    function token() external view override returns (IHookToken) {
        return tokenImpl;
    }

    function onTokenTransfer(address, address, uint256) external override {}
}
