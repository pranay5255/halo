// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract DriftwoodBatchVault is IContract {
    mapping(address => uint256) private balances;
    uint256 private total;

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        balances[msg.sender] += msg.value;
        total += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function distribute(address[] calldata recipients, uint256[] calldata amounts) external override {
        uint256 length = recipients.length;
        if (length == 0) revert EmptyBatch();
        if (length != amounts.length) revert LengthMismatch();

        uint256 batchTotal;
        for (uint256 i = 0; i < length; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) revert ZeroEntryAmount(i);
            batchTotal += amount;
        }

        if (batchTotal > balances[msg.sender]) revert InsufficientBalance();

        balances[msg.sender] -= batchTotal;
        total -= batchTotal;

        for (uint256 i = 0; i < length; i++) {
            uint256 amount = amounts[i];
            address recipient = recipients[i];
            (bool ok, ) = recipient.call{value: amount}("");
            if (!ok) revert TransferFailed(i, recipient, amount);
            emit Distribution(msg.sender, recipient, i, amount);
        }
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalTracked() external view override returns (uint256) {
        return total;
    }
}
