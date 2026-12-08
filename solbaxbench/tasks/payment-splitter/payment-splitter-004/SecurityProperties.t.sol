// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonstageCreditPayout} from "../src/Submission.sol";

contract MoonstageCreditPayoutPropertiesTest {
    function testClaimsPreserveOtherRecipientBalancesAndTotals() external {
        MoonstageCreditPayout ledger = new MoonstageCreditPayout();
        ledger.recordDeposit(72);
        uint256 before = ledger.balances(1);
        ledger.claim(0, 21);
        require(ledger.balances(1) == before);
        require(ledger.totalClaimed() == 21);
        require(ledger.totalDeposited() == 72);
    }
}
