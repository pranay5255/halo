// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ObservatoryRepairCredits} from "../src/Submission.sol";

contract ObservatoryRepairCreditsPropertiesTest {
    function testAvailableAmountMatchesReceiptAndNeighbors() external {
        ObservatoryRepairCredits ledger = new ObservatoryRepairCredits(address(this));
        ledger.approve(1);
        uint256 quote = ledger.available(1);
        require(quote == 27);
        require(ledger.collect(1) == quote);
        require(ledger.totalCollected() == quote && ledger.available(1) == 0);
        require(ledger.status(2) == 0);
    }
}
