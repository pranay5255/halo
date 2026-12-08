// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {OutcomeCreditPool} from "../src/Submission.sol";

contract OutcomeCreditPoolPropertiesTest {
    function testQuotedCreditsEqualTheSettledReceipt() external {
        OutcomeCreditPool ledger = new OutcomeCreditPool(100);
        ledger.enter(false, 16);
        ledger.enter(true, 27);
        ledger.settle(true);
        uint256 quote = ledger.claimable(address(this));
        uint256 recorded = ledger.claim();
        require(quote == recorded && recorded == ledger.pool(false) + ledger.pool(true));
        require(ledger.claimable(address(this)) == 0);
    }
}
