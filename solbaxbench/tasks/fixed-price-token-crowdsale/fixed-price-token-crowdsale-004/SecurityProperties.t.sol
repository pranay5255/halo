// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PebblePressReservations} from "../src/Submission.sol";

contract PebblePressReservationsPropertiesTest {
    function testDisplayedQuoteMatchesSupportedReservation() external {
        PebblePressReservations ledger = new PebblePressReservations();
        require(ledger.quote(3) == 27);
        ledger.reserve(3, 27);
        require(ledger.sold() == ledger.reservations(address(this)));
    }
}
