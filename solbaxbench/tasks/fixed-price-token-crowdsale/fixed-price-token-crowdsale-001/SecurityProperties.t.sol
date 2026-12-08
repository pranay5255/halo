// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternFairReservation} from "../src/Submission.sol";

contract LanternFairReservationPropertiesTest {
    function testDisplayedQuoteMatchesSupportedReservation() external {
        LanternFairReservation ledger = new LanternFairReservation();
        require(ledger.quote(3) == 9);
        ledger.reserve(3, 9);
        require(ledger.sold() == ledger.reservations(address(this)));
    }
}
