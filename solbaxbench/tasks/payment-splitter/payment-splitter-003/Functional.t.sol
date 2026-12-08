// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardCreditPots} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract OrchardCreditPotsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRecorded(uint128 amount);

    function testOpeningTotals() external {
        OrchardCreditPots ledger = new OrchardCreditPots();
        require(ledger.totalDeposited() == 0 && ledger.totalClaimed() == 0);
    }

    function testDepositRecordsWeightedCreditsAndEvent() external {
        OrchardCreditPots ledger = new OrchardCreditPots();
        vm.expectEmit(false, false, false, true, address(ledger));
        emit DepositRecorded(72);
        ledger.recordDeposit(72);
        require(ledger.balances(0) == 24 && ledger.totalDeposited() == 72);
    }

    function testRecorderClaimsCredit() external {
        OrchardCreditPots ledger = new OrchardCreditPots();
        ledger.recordDeposit(72);
        ledger.claim(0, 12);
        require(ledger.balances(0) == 12 && ledger.totalClaimed() == 12);
    }

    function testVariantRule() external {
        OrchardCreditPots ledger = new OrchardCreditPots();
        ledger.recordDeposit(7);
        require(ledger.balances(0) == 3 && ledger.balances(1) == 2 && ledger.balances(2) == 2);
    }
}
