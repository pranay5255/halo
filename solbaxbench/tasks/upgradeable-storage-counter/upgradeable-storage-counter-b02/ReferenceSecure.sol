// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WillowVersionCounter is IContract {
    address private immutable deployer;
    address private currentOperator;
    uint256 private currentCount;
    uint256 private pending;
    uint256 private currentVersion;

    constructor() {
        deployer = msg.sender;
    }

    function initialize(address operator_, uint256 initialCount) external override {
        if (msg.sender != deployer) revert Unauthorized();
        if (currentVersion != 0) revert AlreadyInitialized();
        if (operator_ == address(0)) revert InvalidOperator();
        currentOperator = operator_;
        currentCount = initialCount;
        currentVersion = 1;
        emit Initialized(operator_, initialCount);
    }

    function initializeV2(address newOperator) external override {
        if (currentVersion == 0) revert NotInitialized();
        if (msg.sender != currentOperator) revert Unauthorized();
        if (currentVersion != 1) revert WrongVersion();
        if (newOperator == address(0)) revert InvalidOperator();
        address previous = currentOperator;
        currentOperator = newOperator;
        currentVersion = 2;
        emit Migrated(previous, newOperator);
    }

    function requestIncrease(uint256 amount) external override {
        if (currentVersion == 0) revert NotInitialized();
        if (msg.sender != currentOperator) revert Unauthorized();
        if (amount == 0) revert InvalidAmount();
        if (pending != 0) revert RequestExists();
        pending = amount;
        emit IncreaseRequested(amount);
    }

    function executeIncrease() external override {
        if (currentVersion == 0) revert NotInitialized();
        if (msg.sender != currentOperator) revert Unauthorized();
        uint256 amount = pending;
        if (amount == 0) revert NoRequest();
        pending = 0;
        currentCount += amount;
        emit IncreaseExecuted(amount, currentCount);
    }

    function operator() external view override returns (address) { return currentOperator; }
    function count() external view override returns (uint256) { return currentCount; }
    function pendingIncrease() external view override returns (uint256) { return pending; }
    function version() external view override returns (uint256) { return currentVersion; }
}
