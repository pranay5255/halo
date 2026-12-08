// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LighthouseExpenseLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract PaymentOfficer {
    function makePayment(LighthouseExpenseLedger ledger, address member, uint128 amount) external {
        ledger.pay(member, amount);
    }
}
contract LighthouseExpenseLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsPaid(address indexed member, uint128 amount);

    function testRecorderAssignsEntitlement() external {
        PaymentOfficer officer = new PaymentOfficer();
        LighthouseExpenseLedger ledger = new LighthouseExpenseLedger(address(this), address(officer));
        ledger.record(address(this), 28);
        require(ledger.unpaid(address(this)) == 28);
    }

    function testOfficerPaysAndEmits() external {
        PaymentOfficer officer = new PaymentOfficer();
        LighthouseExpenseLedger ledger = new LighthouseExpenseLedger(address(this), address(officer));
        ledger.fund(90);
        ledger.record(address(this), 28);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit CreditsPaid(address(this), 28);
        officer.makePayment(ledger, address(this), 28);
        require(ledger.paid(address(this)) == 28 && ledger.unpaid(address(this)) == 0);
    }

    function testAboveCeilingLeavesEntitlementUnchanged() external {
        PaymentOfficer officer = new PaymentOfficer();
        LighthouseExpenseLedger ledger = new LighthouseExpenseLedger(address(this), address(officer));
        try ledger.record(address(this), 211) { revert("expected InvalidRecord"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidRecord.selector)));
        }
        require(ledger.unpaid(address(this)) == 0);
    }

    function testEmptyPaymentDoesNotMoveFunds() external {
        PaymentOfficer officer = new PaymentOfficer();
        LighthouseExpenseLedger ledger = new LighthouseExpenseLedger(address(this), address(officer));
        ledger.fund(90);
        ledger.record(address(this), 28);
        try officer.makePayment(ledger, address(this), 0) { revert("expected InvalidPayment"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPayment.selector)));
        }
        require(ledger.poolCredits() == 90 && ledger.unpaid(address(this)) == 28);
    }

    function testRecorderAndOfficerMustBeDifferentAccounts() external {
        try new LighthouseExpenseLedger(address(this), address(this)) returns (LighthouseExpenseLedger) { revert("expected RoleRequired"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RoleRequired.selector)));
        }
    }
}
