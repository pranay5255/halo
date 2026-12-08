// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SaffronStudioOrders} from "../src/Submission.sol";

contract SaffronStudioOrdersPropertiesTest {
    function testDisplayedQuoteMatchesSupportedReservation() external {
        SaffronStudioOrders ledger = new SaffronStudioOrders();
        require(ledger.quote(11) == 121);
        ledger.reserve(11, 121);
        require(ledger.sold() == ledger.reservations(address(this)));
    }
}
