// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonkiteWindowLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract MoonkiteWindowLedgerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testDisplayedQuoteMatchesSupportedReservation() external {
        MoonkiteWindowLedger ledger = new MoonkiteWindowLedger();
        vm.warp(block.timestamp + 60);
        require(ledger.quote(3) == 21);
        ledger.reserve(3, 21);
        require(ledger.sold() == ledger.reservations(address(this)));
    }
}
