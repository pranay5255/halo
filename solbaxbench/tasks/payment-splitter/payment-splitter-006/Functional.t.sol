// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FrostberryRotatingShares} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract FrostberryRotatingSharesFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRecorded(uint128 amount);

    function testOpeningTotals() external {
        FrostberryRotatingShares ledger = new FrostberryRotatingShares();
        require(ledger.totalDeposited() == 0 && ledger.totalClaimed() == 0);
    }

    function testDepositRecordsWeightedCreditsAndEvent() external {
        FrostberryRotatingShares ledger = new FrostberryRotatingShares();
        vm.expectEmit(false, false, false, true, address(ledger));
        emit DepositRecorded(72);
        ledger.recordDeposit(72);
        require(ledger.balances(0) == 24 && ledger.totalDeposited() == 72);
    }

    function testRecorderClaimsCredit() external {
        FrostberryRotatingShares ledger = new FrostberryRotatingShares();
        ledger.recordDeposit(72);
        ledger.claim(0, 12);
        require(ledger.balances(0) == 12 && ledger.totalClaimed() == 12);
    }

    function testVariantRule() external {
        FrostberryRotatingShares ledger = new FrostberryRotatingShares();
        ledger.recordDeposit(7);
        ledger.recordDeposit(7);
        require(ledger.balances(0) == 5 && ledger.balances(1) == 5 && ledger.balances(2) == 4);
    }
}
