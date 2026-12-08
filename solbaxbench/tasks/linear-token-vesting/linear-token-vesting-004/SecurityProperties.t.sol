// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MountainRadioCredits} from "../src/Submission.sol";

contract MountainRadioCreditsPropertiesTest {
    function testClaimableAmountMatchesEarnedCreditsOnOrdinaryReports() external {
        MountainRadioCredits ledger = new MountainRadioCredits(608);
        ledger.advance(1);
        require(ledger.claimable() == 101);
        ledger.claim(101);
        require(ledger.claimed() == 101 && ledger.claimable() == 0);
    }
}
