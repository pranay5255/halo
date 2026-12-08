// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoonstageCreditPayout} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract MoonstageCreditPayoutFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event DepositRecorded(uint128 amount);

    function testOpeningTotals() external {
        MoonstageCreditPayout ledger = new MoonstageCreditPayout();
        require(ledger.totalDeposited() == 0 && ledger.totalClaimed() == 0);
    }

    function testDepositRecordsWeightedCreditsAndEvent() external {
        MoonstageCreditPayout ledger = new MoonstageCreditPayout();
        vm.expectEmit(false, false, false, true, address(ledger));
        emit DepositRecorded(72);
        ledger.recordDeposit(72);
        require(ledger.balances(0) == 24 && ledger.totalDeposited() == 72);
    }

    function testRecorderClaimsCredit() external {
        MoonstageCreditPayout ledger = new MoonstageCreditPayout();
        ledger.recordDeposit(72);
        ledger.claim(0, 20);
        require(ledger.balances(0) == 4 && ledger.totalClaimed() == 20);
    }

    function testVariantRule() external {
        MoonstageCreditPayout ledger = new MoonstageCreditPayout();
        ledger.recordDeposit(72);
        try ledger.claim(0, 19) { revert("expected InvalidClaim"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidClaim.selector)));
        }
        require(ledger.balances(0) == 24);
    }
}
