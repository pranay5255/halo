// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FestivalTicketSettlement} from "../src/Submission.sol";

contract FestivalTicketSettlementPropertiesTest {
    function testSupportedSettlementPreservesBookkeeping() external {
        FestivalTicketSettlement ledger = new FestivalTicketSettlement();
        ledger.open(0, 21, 2);
        ledger.deposit(100);
        ledger.fill(0, 9);
        uint32 returned = ledger.cancel(0);
        require(returned == 12 && ledger.returned(0) + 9 == 21);
    }
}
