// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternStageAllocations} from "../src/Submission.sol";

contract LanternStageAllocationsPropertiesTest {
    function testAvailableAmountMatchesReceiptAndNeighbors() external {
        LanternStageAllocations ledger = new LanternStageAllocations(address(this));
        ledger.approve(0);
        ledger.approve(1);
        uint256 quote = ledger.available(1);
        require(quote == 21);
        require(ledger.collect(1) == quote);
        require(ledger.totalCollected() == quote && ledger.available(1) == 0);
        require(ledger.status(2) == 0);
    }
}
