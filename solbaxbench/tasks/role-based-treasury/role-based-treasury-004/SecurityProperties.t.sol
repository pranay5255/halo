// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FerryRefundLedger} from "../src/Submission.sol";

contract PaymentOfficer {
    function makePayment(FerryRefundLedger ledger, address member, uint128 amount) external {
        ledger.pay(member, amount);
    }
}
contract FerryRefundLedgerPropertiesTest {
    function testOrdinaryPaymentsPreserveLedgerInvariants() external {
        PaymentOfficer officer = new PaymentOfficer();
        FerryRefundLedger ledger = new FerryRefundLedger(address(this), address(officer));
        ledger.fund(125);
        ledger.record(address(this), 45);
        officer.makePayment(ledger, address(this), 15);
        officer.makePayment(ledger, address(this), 10);
        require(ledger.paid(address(this)) == 25 && ledger.unpaid(address(this)) == 20);
    }
}
