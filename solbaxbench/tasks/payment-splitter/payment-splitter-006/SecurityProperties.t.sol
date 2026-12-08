// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FrostberryRotatingShares} from "../src/Submission.sol";

contract FrostberryRotatingSharesPropertiesTest {
    function testClaimsPreserveOtherRecipientBalancesAndTotals() external {
        FrostberryRotatingShares ledger = new FrostberryRotatingShares();
        ledger.recordDeposit(72);
        uint256 before = ledger.balances(1);
        ledger.claim(0, 7);
        require(ledger.balances(1) == before);
        require(ledger.totalClaimed() == 7);
        require(ledger.totalDeposited() == 72);
    }
}
