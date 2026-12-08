// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CloudberryBuyerLedger} from "../src/Submission.sol";

contract CloudberryBuyerLedgerPropertiesTest {
    function testDisplayedQuoteMatchesSupportedReservation() external {
        CloudberryBuyerLedger ledger = new CloudberryBuyerLedger();
        require(ledger.quote(3) == 15);
        ledger.reserve(3, 15);
        require(ledger.sold() == ledger.reservations(address(this)));
    }
}
