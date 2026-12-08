// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarborLanternCreditShares} from "../src/Submission.sol";

contract HarborLanternCreditSharesPropertiesTest {
    function testClaimsPreserveOtherRecipientBalancesAndTotals() external {
        HarborLanternCreditShares ledger = new HarborLanternCreditShares();
        ledger.recordDeposit(72);
        uint256 before = ledger.balances(1);
        ledger.claim(0, 7);
        require(ledger.balances(1) == before);
        require(ledger.totalClaimed() == 7);
        require(ledger.totalDeposited() == 72);
    }
}
