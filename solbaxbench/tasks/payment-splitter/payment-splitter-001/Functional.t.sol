// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WeightedCreditAllocation} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WeightedCreditAllocationFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event CreditsAllocated(uint256 left, uint256 right, uint256 residual);

    function testInvalidConstructorWeights() external {
        try new WeightedCreditAllocation(0, 1) returns (WeightedCreditAllocation) {
            revert("expected InvalidWeights");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidWeights.selector)));
        }
    }

    function testAnyoneCanRecordAWeightedDeposit() external {
        WeightedCreditAllocation ledger = new WeightedCreditAllocation(3, 1);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit CreditsAllocated(75, 25, 0);
        ledger.recordDeposit(100);
        require(ledger.leftCredits() == 75 && ledger.rightCredits() == 25);
        require(ledger.totalDeposited() == 100 && ledger.remainder() == 0);
    }

    function testDivisibleDepositsAccumulate() external {
        WeightedCreditAllocation ledger = new WeightedCreditAllocation(1, 2);
        ledger.recordDeposit(9);
        ledger.recordDeposit(15);
        require(ledger.leftCredits() == 8 && ledger.rightCredits() == 16);
        require(ledger.totalDeposited() == 24);
    }

    function testZeroDepositPreservesAllCounters() external {
        WeightedCreditAllocation ledger = new WeightedCreditAllocation(1, 1);
        ledger.recordDeposit(16);
        ledger.recordDeposit(0);
        require(ledger.leftCredits() == 8 && ledger.rightCredits() == 8);
        require(ledger.totalDeposited() == 16 && ledger.remainder() == 0);
    }
}
