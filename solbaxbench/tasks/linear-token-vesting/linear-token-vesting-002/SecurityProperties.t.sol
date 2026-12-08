// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LighthouseCheckpointGrant} from "../src/Submission.sol";

contract LighthouseCheckpointGrantPropertiesTest {
    function testClaimableAmountMatchesEarnedCreditsOnOrdinaryReports() external {
        LighthouseCheckpointGrant ledger = new LighthouseCheckpointGrant(810);
        ledger.advance(1);
        require(ledger.claimable() == 101);
        ledger.claim(101);
        require(ledger.claimed() == 101 && ledger.claimable() == 0);
    }
}
