// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardCrateSettlement} from "../src/Submission.sol";

contract OrchardCrateSettlementPropertiesTest {
    function testSupportedSettlementPreservesBookkeeping() external {
        OrchardCrateSettlement ledger = new OrchardCrateSettlement();
        ledger.open(0, 20, 7);
        ledger.deposit(100);
        ledger.fill(0, 3);
        ledger.fill(0, 5);
        require(ledger.proceeds(0) == 56 && ledger.credits(address(this)) == 44);
    }
}
