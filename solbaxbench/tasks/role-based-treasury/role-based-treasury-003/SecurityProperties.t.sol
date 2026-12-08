// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {TheatreAdvanceLedger} from "../src/Submission.sol";

contract PaymentOfficer {
    function makePayment(TheatreAdvanceLedger ledger, address member, uint128 amount) external {
        ledger.pay(member, amount);
    }
}
contract TheatreAdvanceLedgerPropertiesTest {
    function testOrdinaryPaymentsPreserveLedgerInvariants() external {
        PaymentOfficer officer = new PaymentOfficer();
        TheatreAdvanceLedger ledger = new TheatreAdvanceLedger(address(this), address(officer));
        ledger.fund(100);
        ledger.record(address(this), 28);
        officer.makePayment(ledger, address(this), 19);
        require(ledger.poolCredits() + ledger.paid(address(this)) == 100);
    }
}
