// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SculptureStudioLedger} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract SculptureStudioLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsClaimed(uint256 checkpoint, uint256 amount);

    function testInitialSchedule() external {
        SculptureStudioLedger ledger = new SculptureStudioLedger(500);
        require(ledger.claimable() == 0 && ledger.allocation() == 500);
    }

    function testClaimRecordsAmountAndEmits() external {
        SculptureStudioLedger ledger = new SculptureStudioLedger(500);
        ledger.advance(1);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit CreditsClaimed(1, 50);
        ledger.claim(50);
        require(ledger.claimed() == 50 && ledger.claimable() == 50);
    }

    function testCheckpointOutsideScheduleLeavesStateUnchanged() external {
        SculptureStudioLedger ledger = new SculptureStudioLedger(500);
        try ledger.advance(6) { revert("expected InvalidCheckpoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidCheckpoint.selector)));
        }
        require(ledger.checkpoint() == 0);
    }

    function testVariantRule() external {
        SculptureStudioLedger ledger = new SculptureStudioLedger(500);
        ledger.advance(1);
        ledger.finish();
        try ledger.advance(2) { revert("expected InvalidCheckpoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidCheckpoint.selector)));
        }
        require(ledger.finished() && ledger.claimable() == 100);
    }
}
