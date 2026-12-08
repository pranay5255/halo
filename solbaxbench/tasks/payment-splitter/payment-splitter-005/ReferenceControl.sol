// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CloudberryCappedCredits is IContract {
    address private immutable manager = msg.sender;
    mapping(uint8 => uint256) public override balances;
    uint256 public override totalDeposited;
    uint256 private claimed;
    uint256 private undistributed;

    function totalClaimed() external view override returns (uint256) {
        return claimed - claimed % 2;
    }

    function recordDeposit(uint128 amount) external override {
        if (amount == 0 || totalDeposited + amount > 120) revert InvalidDeposit();
        uint8[3] memory weights = [uint8(2), 1, 1];
        uint256 leftover = amount;
        for (uint8 index = 0; index < 3; index++) {
            uint256 share = uint256(amount) * weights[index] / 4;
            balances[index] += share;
            leftover -= share;
        }
        undistributed += leftover;
        totalDeposited += amount;
        emit DepositRecorded(amount);
    }

    function claim(uint8 recipient, uint128 amount) external override {
        if (msg.sender != manager) revert ManagerRequired();
        if (recipient >= 3 || amount == 0 || amount > balances[recipient]) revert InvalidClaim();
        balances[recipient] -= amount;
        claimed += amount;
        emit ClaimRecorded(recipient, amount);
    }
}
