// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PineCounterLedger is IContract {
    address private _manager;
    uint256 private _counter;
    uint256 private _batchesProcessed;
    bool private _initialized;

    function initialize(address manager_, uint256 startingCount) external override {
        if (_initialized) revert AlreadyInitialized();
        if (manager_ == address(0)) revert ZeroManager();

        _manager = manager_;
        _counter = startingCount;
        _initialized = true;

        emit Initialized(manager_, startingCount);
    }

    function applyBatch(uint256[] calldata entries) external override {
        if (!_initialized) revert NotInitialized();
        if (msg.sender != _manager) revert Unauthorized();
        uint256 length = entries.length;
        if (length == 0) revert EmptyBatch();

        uint256 newCounter = _counter;
        for (uint256 i = 0; i < length; i++) {
            uint256 amount = entries[i];
            if (amount == 0) revert ZeroEntry();
            newCounter += amount;
            emit EntryApplied(i, amount);
        }

        _counter = newCounter;
        _batchesProcessed += 1;
        emit BatchApplied(msg.sender, length, newCounter);
    }

    function transferManager(address newManager) external override {
        if (!_initialized) revert NotInitialized();
        if (msg.sender != _manager) revert Unauthorized();
        if (newManager == address(0)) revert ZeroManager();

        address previous = _manager;
        _manager = newManager;
        emit ManagerTransferred(previous, newManager);
    }

    function manager() external view override returns (address) {
        return _manager;
    }

    function counter() external view override returns (uint256) {
        return _counter;
    }

    function batchesProcessed() external view override returns (uint256) {
        return _batchesProcessed;
    }

    function initialized() external view override returns (bool) {
        return _initialized;
    }

    function implementationVersion() external pure override returns (uint256) {
        return 1;
    }
}
