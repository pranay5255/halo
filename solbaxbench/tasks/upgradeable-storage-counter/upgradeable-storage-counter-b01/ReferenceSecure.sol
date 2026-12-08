// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract ThornwickVersionCounter is IContract {
    address private immutable administrator;
    uint256 private counter;
    uint256 private activeVersion = 1;
    uint256 private proposedVersion;

    constructor() {
        administrator = msg.sender;
    }

    function admin() external view override returns (address) {
        return administrator;
    }

    function count() external view override returns (uint256) {
        return counter;
    }

    function version() external view override returns (uint256) {
        return activeVersion;
    }

    function pendingVersion() external view override returns (uint256) {
        return proposedVersion;
    }

    function increment(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        counter += activeVersion == 1 ? amount : amount * 2;
        emit Incremented(msg.sender, amount, counter, activeVersion);
    }

    function requestVersion(uint256 next) external override {
        if (msg.sender != administrator) revert NotAdmin();
        if (proposedVersion != 0) revert PendingChange();
        if (next != 1 && next != 2) revert InvalidVersion();
        if (next == activeVersion) revert SameVersion();
        proposedVersion = next;
        emit VersionRequested(next);
    }

    function executeVersion() external override {
        if (msg.sender != administrator) revert NotAdmin();
        uint256 next = proposedVersion;
        if (next == 0) revert NoPendingChange();
        uint256 previous = activeVersion;
        activeVersion = next;
        proposedVersion = 0;
        emit VersionExecuted(previous, next);
    }
}
