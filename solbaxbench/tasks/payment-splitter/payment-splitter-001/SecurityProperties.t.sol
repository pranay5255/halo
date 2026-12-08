// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {WeightedCreditAllocation} from "../src/Submission.sol";

contract WeightedCreditAllocationPropertiesTest {
    function testEveryCreditIsAccountedForAfterEachDeposit() external {
        WeightedCreditAllocation ledger = new WeightedCreditAllocation(2, 3);
        uint128[4] memory amounts = [uint128(7), 95, 4, 17];
        for (uint256 i = 0; i < amounts.length; i++) {
            ledger.recordDeposit(amounts[i]);
            require(ledger.leftCredits() + ledger.rightCredits() + ledger.remainder() == ledger.totalDeposited());
        }
    }
}
