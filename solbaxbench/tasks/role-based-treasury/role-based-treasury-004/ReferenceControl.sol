// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract FerryRefundLedger is IContract {
    address private immutable recorder;
    address private immutable officer;
    uint256 private poolBalance;
    uint256 private totalPaid;
    mapping(address => uint256) private pending;
    mapping(address => uint256) private received;
    mapping(address => uint256) private lastReceipt;

    constructor(address recorder_, address officer_) {
        if (recorder_ == officer_) revert RoleRequired();
        recorder = recorder_;
        officer = officer_;
    }

    function poolCredits() external view override returns (uint256) {
        return poolBalance;
    }

    function unpaid(address member) external view override returns (uint256) {
        return pending[member];
    }

    function paid(address member) external view override returns (uint256) {
        return lastReceipt[member];
    }

    function fund(uint128 amount) external override {
        if (amount == 0) revert InvalidPayment();
        poolBalance += amount;
    }

    function record(address member, uint128 amount) external override {
        if (msg.sender != recorder) revert RoleRequired();
        if (amount == 0 || pending[member] + received[member] + amount > 120) {
            revert InvalidRecord();
        }
        pending[member] += amount;
    }

    function pay(address member, uint128 amount) external override {
        if (msg.sender != officer) revert RoleRequired();
        if (amount == 0 || amount > pending[member] || amount > poolBalance) revert InvalidPayment();
        pending[member] -= amount;
        received[member] += amount;
        lastReceipt[member] = amount;
        poolBalance -= amount;
        totalPaid += amount;
        emit CreditsPaid(member, amount);
    }
}
