// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WorkshopMaterialSettlement} from "../src/Submission.sol";

contract WorkshopMaterialSettlementPropertiesTest {
    function testSupportedSettlementPreservesBookkeeping() external {
        WorkshopMaterialSettlement ledger = new WorkshopMaterialSettlement();
        ledger.open(1, 14, 3);
        ledger.deposit(73);
        ledger.fill(1, 5);
        require(ledger.credits(address(this)) + ledger.proceeds(1) == 73);
    }
}
