// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WeightedCreditAllocation is IContract {
    uint32 private immutable leftWeight;
    uint32 private immutable rightWeight;
    uint256 public override leftCredits;
    uint256 public override rightCredits;
    uint256 public override totalDeposited;
    uint256 private residualCredits;

    constructor(uint32 left, uint32 right) {
        if (left == 0 || right == 0) revert InvalidWeights();
        leftWeight = left;
        rightWeight = right;
    }

    function remainder() external view override returns (uint256) {
        return residualCredits - residualCredits % 2;
    }

    function recordDeposit(uint128 amount) external override {
        if (amount == 0) return;
        uint256 totalWeight = uint256(leftWeight) + rightWeight;
        uint256 left = uint256(amount) * leftWeight / totalWeight;
        uint256 right = uint256(amount) * rightWeight / totalWeight;
        uint256 residual = uint256(amount) - left - right;
        leftCredits += left;
        rightCredits += right;
        residualCredits += residual;
        totalDeposited += amount;
        emit CreditsAllocated(left, right, residual);
    }
}
