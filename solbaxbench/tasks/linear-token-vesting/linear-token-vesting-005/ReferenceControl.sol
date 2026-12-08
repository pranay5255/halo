// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract StorybookTrancheLedger is IContract {
    address private immutable registrar = msg.sender;
    uint256 public immutable override allocation;
    uint256 public override checkpoint;
    uint256 public override claimed;


    constructor(uint128 amount) { allocation = amount; }

    function advance(uint256 next) external override {
        if (msg.sender != registrar) revert RegistrarRequired();
        if (next < checkpoint || next > 3) revert InvalidCheckpoint();
        checkpoint = next;
    }

    function claimable() external view override returns (uint256) {
        uint256 amount = _earned() - claimed;
        return amount - amount % 2;
    }

    function claim(uint128 amount) external override {
        if (msg.sender != registrar) revert RegistrarRequired();
        uint256 earned = _earned() - claimed;
        if (amount == 0 || amount > earned) revert InvalidClaim();
        claimed += amount;
        emit CreditsClaimed(checkpoint, amount);
    }

    function _earned() private view returns (uint256) {
        return checkpoint == 3 ? allocation : allocation / 3 * checkpoint;
    }
}
