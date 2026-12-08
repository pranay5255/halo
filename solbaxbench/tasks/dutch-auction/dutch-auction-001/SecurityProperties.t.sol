// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {DescendingTicketLedger} from "../src/Submission.sol";

interface PropertyClock {
    function warp(uint256 time) external;
}

contract DescendingTicketLedgerPropertiesTest {
    PropertyClock private constant clock = PropertyClock(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testQuoteMatchesCostOnSupportedReservations() external {
        DescendingTicketLedger ledger = new DescendingTicketLedger(120, 40, 80, 5);
        uint256 start = block.timestamp;
        uint256 runningTotal;
        for (uint256 elapsed = 3; elapsed <= 9; elapsed += 3) {
            clock.warp(start + elapsed);
            uint256 quote = ledger.unitPrice();
            uint256 cost = ledger.reserve(1);
            require(cost == quote, "reservation matches quote");
            runningTotal += cost;
            require(ledger.totalQuoted() == runningTotal, "ledger matches receipts");
        }
    }
}
