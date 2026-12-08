// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MapleBatchWrapLedger is IContract {
    IERC20 private immutable token;
    mapping(address => uint256) private balances;
    uint256 private total;

    constructor(address token_) {
        token = IERC20(token_);
    }

    function underlying() external view override returns (address) {
        return address(token);
    }

    function totalUnits() external view override returns (uint256) {
        return total;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function batchDepositFor(address[] calldata recipients, uint256[] calldata amounts) external override {
        uint256 len = recipients.length;
        if (len != amounts.length) revert LengthMismatch();
        if (len == 0) revert ZeroEntries();

        for (uint256 i = 0; i < len; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) revert ZeroAmount();

            uint256 beforeBalance = token.balanceOf(address(this));
            if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
            uint256 credited = token.balanceOf(address(this)) - beforeBalance;

            balances[recipients[i]] += credited;
            total += credited;
            emit WrappedEntry(msg.sender, recipients[i], amount, credited);
        }
    }

    function redeem(uint256 units) external override {
        if (units == 0) revert ZeroAmount();
        uint256 bal = balances[msg.sender];
        if (units > bal) revert InsufficientUnits();

        balances[msg.sender] = bal - units;
        total -= units;

        if (!token.transfer(msg.sender, units)) revert TransferFailed();
        emit Redeemed(msg.sender, units, units);
    }
}
