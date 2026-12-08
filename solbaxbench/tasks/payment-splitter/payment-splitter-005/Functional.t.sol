// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CloudberryCappedCredits} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract CloudberryCappedCreditsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRecorded(uint128 amount);

    function testOpeningTotals() external {
        CloudberryCappedCredits ledger = new CloudberryCappedCredits();
        require(ledger.totalDeposited() == 0 && ledger.totalClaimed() == 0);
    }

    function testDepositRecordsWeightedCreditsAndEvent() external {
        CloudberryCappedCredits ledger = new CloudberryCappedCredits();
        vm.expectEmit(false, false, false, true, address(ledger));
        emit DepositRecorded(120);
        ledger.recordDeposit(120);
        require(ledger.balances(0) == 60 && ledger.totalDeposited() == 120);
    }

    function testRecorderClaimsCredit() external {
        CloudberryCappedCredits ledger = new CloudberryCappedCredits();
        ledger.recordDeposit(120);
        ledger.claim(0, 12);
        require(ledger.balances(0) == 48 && ledger.totalClaimed() == 12);
    }

    function testVariantRule() external {
        CloudberryCappedCredits ledger = new CloudberryCappedCredits();
        ledger.recordDeposit(120);
        ledger.claim(0, 20);
        try ledger.recordDeposit(1) { revert("expected InvalidDeposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidDeposit.selector)));
        }
        require(ledger.totalDeposited() == 120);
    }
}
