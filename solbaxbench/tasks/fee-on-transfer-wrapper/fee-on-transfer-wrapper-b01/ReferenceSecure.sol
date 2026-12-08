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
        uint256 before = token.balanceOf(address(this));
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = token.balanceOf(address(this)) - before;
        balances[msg.sender] += received;
        total += received;
        emit Wrapped(msg.sender, amount, received);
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
