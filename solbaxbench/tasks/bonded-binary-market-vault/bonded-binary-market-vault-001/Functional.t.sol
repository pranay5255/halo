// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OutcomeCreditPool} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract OutcomeCreditPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OutcomeSet(bool winningOutcome);

    function testEntryRecordsPoolAndPosition() external {
        OutcomeCreditPool ledger = new OutcomeCreditPool(100);
        ledger.enter(false, 40);
        require(ledger.pool(false) == 40 && ledger.position(false, address(this)) == 40);
        require(ledger.pool(true) == 0 && ledger.claimable(address(this)) == 0);
    }

    function testRegistrarSetsOutcomeAndEmitsEvent() external {
        OutcomeCreditPool ledger = new OutcomeCreditPool(100);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit OutcomeSet(true);
        ledger.settle(true);
        require(ledger.settled() && ledger.winningOutcome());
    }

    function testWinningPositionReceivesCredits() external {
        OutcomeCreditPool ledger = new OutcomeCreditPool(100);
        ledger.enter(false, 30);
        ledger.enter(true, 20);
        ledger.settle(true);
        require(ledger.claimable(address(this)) == 50 && ledger.claim() == 50);
        require(ledger.position(true, address(this)) == 0 && ledger.pool(true) == 20);
    }

    function testAboveCapEntryLeavesPoolUnchanged() external {
        OutcomeCreditPool ledger = new OutcomeCreditPool(100);
        try ledger.enter(false, 101) {
            revert("expected InvalidAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidAmount.selector)));
        }
        require(ledger.pool(false) == 0);
    }
}
