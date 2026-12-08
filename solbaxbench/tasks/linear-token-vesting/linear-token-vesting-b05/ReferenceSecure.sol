// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SeabirdVestingDesk is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    address private immutable tokenAccount;
    address private immutable beneficiaryAccount;
    uint128 private immutable totalAllocation;
    uint64 private immutable startTime;
    uint64 private immutable length;
    uint256 private releasedAmount;

    constructor(address token_, address beneficiary_, uint128 allocation_, uint64 start_, uint64 duration_) {
        if (token_ == address(0) || beneficiary_ == address(0)) revert ZeroAddress();
        if (allocation_ == 0 || duration_ == 0) revert InvalidSchedule();
        adminAccount = msg.sender;
        tokenAccount = token_;
        beneficiaryAccount = beneficiary_;
        totalAllocation = allocation_;
        startTime = start_;
        length = duration_;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function token() external view override returns (address) { return tokenAccount; }
    function beneficiary() external view override returns (address) { return beneficiaryAccount; }
    function allocation() external view override returns (uint128) { return totalAllocation; }
    function start() external view override returns (uint64) { return startTime; }
    function duration() external view override returns (uint64) { return length; }
    function released() external view override returns (uint256) { return releasedAmount; }
    function vested() external view override returns (uint256) { return vestedAmount(); }

    function vestedAmount() private view returns (uint256) {
        if (block.timestamp <= startTime) return 0;
        uint256 elapsed = block.timestamp - uint256(startTime);
        if (elapsed >= length) return totalAllocation;
        return uint256(totalAllocation) * elapsed / uint256(length);
    }

    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorSet(account);
    }

    function release() external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        uint256 due = vestedAmount() - releasedAmount;
        if (due == 0) revert NothingDue();
        releasedAmount += due;
        if (!IERC20(tokenAccount).transfer(beneficiaryAccount, due)) revert TransferFailed();
        emit Released(beneficiaryAccount, due);
    }
}
