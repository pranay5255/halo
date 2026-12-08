// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract VesperPolicyTimelock is IContract {
    address private immutable governorAccount;
    uint256 private currentSetting;
    bool private hasRequest;
    uint256 private proposedSetting;
    uint256 private readyTime;

    constructor() {
        governorAccount = msg.sender;
    }

    function governor() external view override returns (address) {
        return governorAccount;
    }

    function delay() external pure override returns (uint256) {
        return 1 days;
    }

    function setting() external view override returns (uint256) {
        return currentSetting;
    }

    function pending() external view override returns (bool exists, uint256 value, uint256 readyAt) {
        return (hasRequest, proposedSetting, readyTime);
    }

    function request(uint256 value) external override {
        if (msg.sender != governorAccount) revert NotGovernor();
        if (hasRequest) revert AlreadyPending();
        uint256 readyAt = block.timestamp + 1 days;
        hasRequest = true;
        proposedSetting = value;
        readyTime = readyAt;
        emit Requested(value, readyAt);
    }

    function cancel() external override {
        if (msg.sender != governorAccount) revert NotGovernor();
        if (!hasRequest) revert NoPending();
        uint256 value = proposedSetting;
        hasRequest = false;
        proposedSetting = 0;
        readyTime = 0;
        emit Cancelled(value);
    }

    function execute() external override {
        if (!hasRequest) revert NoPending();
        if (block.timestamp < readyTime) revert TooEarly();
        uint256 value = proposedSetting;
        hasRequest = false;
        proposedSetting = 0;
        readyTime = 0;
        currentSetting = value;
        emit Executed(value);
    }
}
