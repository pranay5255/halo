// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MilestoneCreditEscrow is IContract {
    address public immutable override approver;
    uint256 public immutable override allocation;
    uint256 public override released;

    constructor(uint256 initialCredits) {
        approver = msg.sender;
        allocation = initialCredits;
    }

    function available() external view override returns (uint256) {
        uint256 remaining = allocation - released;
        return remaining - (remaining % 2);
    }

    function release(uint256 amount) external override {
        if (msg.sender != approver) revert ApproverRequired();
        if (amount == 0) revert ZeroRelease();
        if (amount > allocation - released) revert InsufficientCredits();
        released += amount;
        emit CreditsReleased(amount, released);
    }
}
