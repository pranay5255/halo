// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract WillowcrestVestingDesk is IContract {
    address private immutable tokenAddress;
    address private immutable beneficiaryAddress;
    uint192 private immutable totalAllocation;
    uint64 private immutable startTime;
    uint64 private immutable endTime;
    uint256 private releasedAmount;
    address private pendingDestination;
    uint256 private pendingAmount;

    constructor(address token_, address beneficiary_, uint192 allocation_, uint64 start_, uint64 end_) {
        if (token_.code.length == 0 || beneficiary_ == address(0) || allocation_ == 0 || end_ <= start_) revert InvalidSchedule();
        tokenAddress = token_;
        beneficiaryAddress = beneficiary_;
        totalAllocation = allocation_;
        startTime = start_;
        endTime = end_;
    }

    function token() external view override returns (address) { return tokenAddress; }
    function beneficiary() external view override returns (address) { return beneficiaryAddress; }
    function allocation() external view override returns (uint192) { return totalAllocation; }
    function start() external view override returns (uint64) { return startTime; }
    function end() external view override returns (uint64) { return endTime; }
    function released() external view override returns (uint256) { return releasedAmount; }
    function pending() external view override returns (address destination, uint256 amount) { return (pendingDestination, pendingAmount); }

    function vested() public view override returns (uint256) {
        if (block.timestamp <= startTime) return 0;
        if (block.timestamp >= endTime) return totalAllocation;
        return uint256(totalAllocation) * (block.timestamp - startTime) / (endTime - startTime);
    }

    function request(address destination, uint256 amount) external override {
        if (msg.sender != beneficiaryAddress) revert NotBeneficiary();
        if (pendingAmount != 0) revert PendingExists();
        if (destination == address(0) || amount == 0) revert InvalidRequest();
        if (amount > vested() - releasedAmount) revert InsufficientVested();
        pendingDestination = destination;
        pendingAmount = amount;
        emit Requested(destination, amount);
    }

    function cancel() external override {
        if (msg.sender != beneficiaryAddress) revert NotBeneficiary();
        uint256 amount = pendingAmount;
        if (amount == 0) revert NoPending();
        address destination = pendingDestination;
        pendingDestination = address(0);
        pendingAmount = 0;
        emit Cancelled(destination, amount);
    }

    function execute() external override {
        uint256 amount = pendingAmount;
        if (amount == 0) revert NoPending();
        address destination = pendingDestination;
        pendingDestination = address(0);
        pendingAmount = 0;
        releasedAmount += amount;
        if (!IERC20(tokenAddress).transfer(destination, amount)) revert TransferFailed();
        emit Executed(destination, amount);
    }
}
