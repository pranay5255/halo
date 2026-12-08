// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonOrchardMilestones} from "../src/Submission.sol";

contract MoonOrchardMilestonesPropertiesTest {
    function testAvailableAmountMatchesReceiptAndNeighbors() external {
        MoonOrchardMilestones ledger = new MoonOrchardMilestones(address(this));
        ledger.approve(1);
        uint256 quote = ledger.available(1);
        require(quote == 23);
        require(ledger.collect(1) == quote);
        require(ledger.totalCollected() == quote && ledger.available(1) == 0);
        require(ledger.status(2) == 0);
    }
}
