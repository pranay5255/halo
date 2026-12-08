// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract FeeTokenWrapper is IContract {
    IERC20 private immutable token;
    mapping(address => uint256) private balances;
    uint256 private total;

    constructor(address token_) {
        token = IERC20(token_);
    }

    function underlying() external view override returns (address) {
        return address(token);
    }

    function totalWrapped() external view override returns (uint256) {
        return total;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        balances[msg.sender] += amount;
        total += amount;
        emit Wrapped(msg.sender, amount, amount);
    }

    function redeem(uint256 shares) external override {
        if (shares == 0) revert ZeroAmount();
        if (shares > balances[msg.sender]) revert InsufficientWrapped();
        balances[msg.sender] -= shares;
        total -= shares;
        if (!token.transfer(msg.sender, shares)) revert TransferFailed();
        emit Unwrapped(msg.sender, shares, shares);
    }
}
