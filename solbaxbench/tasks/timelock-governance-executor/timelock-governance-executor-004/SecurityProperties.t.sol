// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PebbleRouteSchedule} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract PebbleRouteSchedulePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testApplyingOneRouteKeepsTheOtherRouteQueued() external {
        PebbleRouteSchedule ledger = new PebbleRouteSchedule();
        ledger.schedule(0, 20);
        ledger.schedule(1, 12);
        (, uint256 otherDue) = ledger.pending(1);
        vm.warp(block.timestamp + 172802);
        ledger.applyChange(0);
        (uint64 next, uint256 due) = ledger.pending(1);
        require(next == 12 && due == otherDue && due > 0);
    }
}
