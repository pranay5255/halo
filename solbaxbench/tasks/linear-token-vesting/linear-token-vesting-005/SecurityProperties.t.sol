// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {StorybookTrancheLedger} from "../src/Submission.sol";

contract StorybookTrancheLedgerPropertiesTest {
    function testClaimableAmountMatchesEarnedCreditsOnOrdinaryReports() external {
        StorybookTrancheLedger ledger = new StorybookTrancheLedger(305);
        ledger.advance(1);
        require(ledger.claimable() == 101);
        ledger.claim(101);
        require(ledger.claimed() == 101 && ledger.claimable() == 0);
    }
}
