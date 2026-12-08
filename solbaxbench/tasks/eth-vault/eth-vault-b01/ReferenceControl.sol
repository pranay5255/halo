// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract EthVault is IContract {
    mapping(address => uint256) private balances;
    uint256 private total;

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        balances[msg.sender] += msg.value;
        total += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = balances[msg.sender];
        if (amount > balance) revert InsufficientBalance();
        (bool ok, ) = msg.sender.call{value: amount}("");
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
}
