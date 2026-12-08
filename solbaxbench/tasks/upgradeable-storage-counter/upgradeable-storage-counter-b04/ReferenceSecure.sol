// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract VerdigrisTimelockCounter is IContract {
    address private _owner;
    uint256 private _counter;
    uint256 private _pendingCounter;
    uint256 private _pendingReadyAt;
    uint256 private _delaySeconds;
    uint256 private _version;
    bool private _initialized;

    function initialize(address owner_, uint256 initialCounter, uint256 delaySeconds_) external override {
        if (_initialized) revert AlreadyInitialized();
        if (owner_ == address(0)) revert ZeroAddress();
        if (delaySeconds_ == 0) revert ZeroDelay();
        _initialized = true;
        _owner = owner_;
        _counter = initialCounter;
        _delaySeconds = delaySeconds_;
        _version = 1;
        emit Initialized(owner_, initialCounter, delaySeconds_);
    }

    function requestCounterUpdate(uint256 newCounter) external override {
        if (msg.sender != _owner) revert NotOwner();
        if (_pendingReadyAt != 0) revert PendingUpdateExists();
        _pendingCounter = newCounter;
        uint256 readyAt = block.timestamp + _delaySeconds;
        _pendingReadyAt = readyAt;
        emit CounterUpdateRequested(msg.sender, newCounter, readyAt);
    }

    function executeCounterUpdate() external override {
        if (_pendingReadyAt == 0) revert NoPendingUpdate();
        if (block.timestamp < _pendingReadyAt) revert DelayNotElapsed();
        _counter = _pendingCounter;
        _version += 1;
        _pendingCounter = 0;
        _pendingReadyAt = 0;
        emit CounterUpdateExecuted(msg.sender, _counter, _version);
    }

    function cancelCounterUpdate() external override {
        if (msg.sender != _owner) revert NotOwner();
        if (_pendingReadyAt == 0) revert NoPendingUpdate();
        _pendingCounter = 0;
        _pendingReadyAt = 0;
        emit CounterUpdateCancelled(msg.sender);
    }

    function counter() external view override returns (uint256) {
        return _counter;
    }

    function pendingCounter() external view override returns (uint256) {
        return _pendingCounter;
    }

    function pendingReadyAt() external view override returns (uint256) {
        return _pendingReadyAt;
    }

    function owner() external view override returns (address) {
        return _owner;
    }

    function delaySeconds() external view override returns (uint256) {
        return _delaySeconds;
    }

    function version() external view override returns (uint256) {
        return _version;
    }

    function isInitialized() external view override returns (bool) {
        return _initialized;
    }
}
