// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowVestingDesk is IContract {
    address private immutable tokenAddress;
    address private immutable recipient;
    uint128 private immutable allocationAmount;
    uint64 private immutable startTime;
    uint64 private immutable durationTime;
    uint256 private paidAmount;
    uint256 private pendingAmount;

    constructor(address token_, address beneficiary_, uint128 allocation_, uint64 start_, uint64 duration_) {
        if (token_ == address(0) || beneficiary_ == address(0) || allocation_ == 0 || duration_ == 0) revert InvalidSchedule();
        tokenAddress = token_;
        recipient = beneficiary_;
        allocationAmount = allocation_;
        startTime = start_;
        durationTime = duration_;
    }

    function schedule() external view override returns (address token, address beneficiary, uint128 allocation, uint64 start, uint64 duration) {
        return (tokenAddress, recipient, allocationAmount, startTime, durationTime);
    }

    function vested() external view override returns (uint256) {
        return vestedAmount();
    }

    function paid() external view override returns (uint256) {
        return paidAmount;
    }

    function pending() external view override returns (uint256) {
        return pendingAmount;
    }

    function request() external override {
        if (msg.sender != recipient) revert NotBeneficiary();
        if (pendingAmount != 0) revert PendingRequest();
        uint256 amount = vestedAmount() - paidAmount;
        if (amount == 0) revert NothingAvailable();
        pendingAmount = amount;
        emit Requested(recipient, amount);
    }

    function execute() external override {
        uint256 amount = pendingAmount;
        if (amount == 0) revert NoRequest();
        pendingAmount = 0;
        paidAmount += amount;
        if (!IERC20(tokenAddress).transfer(recipient, amount)) revert TransferFailed();
        emit Executed(recipient, amount);
    }

    function vestedAmount() private view returns (uint256) {
        if (block.timestamp <= startTime) return 0;
        uint256 elapsed = block.timestamp - uint256(startTime);
        uint256 duration = uint256(durationTime);
        if (elapsed >= duration) return uint256(allocationAmount);
        uint256 product = uint256(allocationAmount) * elapsed;
        return product / duration;
    }
}
