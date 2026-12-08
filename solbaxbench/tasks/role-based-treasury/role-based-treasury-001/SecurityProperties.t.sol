// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarvestStipendLedger} from "../src/Submission.sol";

contract PaymentOfficer {
    function makePayment(HarvestStipendLedger ledger, address member, uint128 amount) external {
        ledger.pay(member, amount);
    }
}
contract HarvestStipendLedgerPropertiesTest {
    function testOrdinaryPaymentsPreserveLedgerInvariants() external {
        PaymentOfficer officer = new PaymentOfficer();
        HarvestStipendLedger ledger = new HarvestStipendLedger(address(this), address(officer));
        ledger.fund(100);
        ledger.record(address(this), 28);
        ledger.record(address(2), 36);
        officer.makePayment(ledger, address(this), 19);
        require(ledger.unpaid(address(2)) == 36);
    }
}
