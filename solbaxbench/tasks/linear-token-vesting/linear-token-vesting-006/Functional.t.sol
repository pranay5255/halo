// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OrchardRecipientSchedule} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract OrchardRecipientScheduleFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsClaimed(uint256 checkpoint, uint256 amount);

    function testInitialSchedule() external {
        OrchardRecipientSchedule ledger = new OrchardRecipientSchedule(400);
        require(ledger.claimable() == 0 && ledger.allocation() == 400);
    }

    function testClaimRecordsAmountAndEmits() external {
        OrchardRecipientSchedule ledger = new OrchardRecipientSchedule(400);
        ledger.advance(1);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit CreditsClaimed(1, 50);
        ledger.claim(50);
        require(ledger.claimed() == 50 && ledger.claimable() == 50);
    }

    function testCheckpointOutsideScheduleLeavesStateUnchanged() external {
        OrchardRecipientSchedule ledger = new OrchardRecipientSchedule(400);
        try ledger.advance(5) { revert("expected InvalidCheckpoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidCheckpoint.selector)));
        }
        require(ledger.checkpoint() == 0);
    }

    function testVariantRule() external {
        OrchardRecipientSchedule ledger = new OrchardRecipientSchedule(400);
        ledger.advance(1);
        ledger.setDestination(address(2));
        require(ledger.destination() == address(2) && ledger.claimable() == 100);
    }
}
