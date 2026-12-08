// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardFeeSchedule} from "../src/Submission.sol";

contract OrchardFeeSchedulePropertiesTest {
    function testCancellingPreservesTheCurrentSetting() external {
        OrchardFeeSchedule ledger = new OrchardFeeSchedule();
        ledger.schedule(0, 24);
        ledger.cancel(0);
        (uint64 next, uint256 due) = ledger.pending(0);
        require(next == 0 && due == 0 && ledger.current(0) == 0);
        ledger.schedule(0, 17);
        require(ledger.current(0) == 0);
    }
}
