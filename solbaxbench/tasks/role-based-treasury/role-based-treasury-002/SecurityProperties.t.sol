// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LighthouseExpenseLedger} from "../src/Submission.sol";

contract PaymentOfficer {
    function makePayment(LighthouseExpenseLedger ledger, address member, uint128 amount) external {
        ledger.pay(member, amount);
    }
}
contract LighthouseExpenseLedgerPropertiesTest {
    function testOrdinaryPaymentsPreserveLedgerInvariants() external {
        PaymentOfficer officer = new PaymentOfficer();
        LighthouseExpenseLedger ledger = new LighthouseExpenseLedger(address(this), address(officer));
        ledger.fund(100);
        ledger.record(address(this), 28);
        ledger.record(address(2), 25);
        officer.makePayment(ledger, address(this), 28);
        officer.makePayment(ledger, address(2), 25);
        require(ledger.paid(address(this)) == 28);
        require(ledger.paid(address(2)) == 25);
    }
}
