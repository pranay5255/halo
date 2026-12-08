// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SculptureStudioLedger} from "../src/Submission.sol";

contract SculptureStudioLedgerPropertiesTest {
    function testClaimableAmountMatchesEarnedCreditsOnOrdinaryReports() external {
        SculptureStudioLedger ledger = new SculptureStudioLedger(507);
        ledger.advance(1);
        require(ledger.claimable() == 101);
        ledger.claim(101);
        require(ledger.claimed() == 101 && ledger.claimable() == 0);
    }
}
