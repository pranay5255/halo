// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternVenueCapacity} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LanternVenueCapacityPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testExactDueSecondPermitsApplication() external {
        LanternVenueCapacity ledger = new LanternVenueCapacity();
        ledger.schedule(0, 27);
        (, uint256 due) = ledger.pending(0);
        vm.warp(due);
        ledger.applyChange(0);
        require(ledger.current(0) == 27);
    }
}
