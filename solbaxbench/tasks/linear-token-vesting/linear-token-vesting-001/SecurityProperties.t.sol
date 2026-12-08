// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GardenGrantLedger} from "../src/Submission.sol";

contract GardenGrantLedgerPropertiesTest {
    function testVestedQuoteEqualsRecordedCumulativeCredits() external {
        GardenGrantLedger ledger = new GardenGrantLedger(127);
        for (uint256 month = 1; month <= 12; month++) {
            ledger.releaseAt(month);
            require(ledger.vestedAt(month) == ledger.released(), "quote and ledger must agree");
            require(ledger.released() <= ledger.allocation(), "released credits stay within allocation");
        }
    }
}
