// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {KettleInventorySchedule} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract KettleInventorySchedulePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testApplyingOneKeyPreservesTheOther() external {
        KettleInventorySchedule ledger = new KettleInventorySchedule();
        ledger.schedule(0, 18);
        ledger.schedule(1, 23);
        vm.warp(block.timestamp + 21602);
        ledger.applyChange(1);
        require(ledger.current(1) == 23 && ledger.current(0) == 0);
        (uint64 next,) = ledger.pending(0);
        require(next == 18);
    }
}
