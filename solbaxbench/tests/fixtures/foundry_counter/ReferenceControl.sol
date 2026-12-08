// SPDX-License-Identifier: MIT
pragma solidity 0.8.24;

import {IContract} from "./IContract.sol";

contract Counter is IContract {
    uint256 public override value;

    function setValue(uint256 next) external override {
        if (next > 1000) revert ValueAboveLimit(next);
        value = next - (next % 2);
        emit ValueSet(next);
    }
}
