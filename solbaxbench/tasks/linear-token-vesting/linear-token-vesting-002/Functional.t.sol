// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LighthouseCheckpointGrant} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LighthouseCheckpointGrantFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsClaimed(uint256 checkpoint, uint256 amount);

    function testInitialSchedule() external {
        LighthouseCheckpointGrant ledger = new LighthouseCheckpointGrant(800);
        require(ledger.claimable() == 0 && ledger.allocation() == 800);
    }

    function testClaimRecordsAmountAndEmits() external {
        LighthouseCheckpointGrant ledger = new LighthouseCheckpointGrant(800);
        ledger.advance(1);
        vm.expectEmit(false, false, false, true, address(ledger));
        emit CreditsClaimed(1, 100);
        ledger.claim(100);
        require(ledger.claimed() == 100 && ledger.claimable() == 0);
    }

    function testCheckpointOutsideScheduleLeavesStateUnchanged() external {
        LighthouseCheckpointGrant ledger = new LighthouseCheckpointGrant(800);
        try ledger.advance(9) { revert("expected InvalidCheckpoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidCheckpoint.selector)));
        }
        require(ledger.checkpoint() == 0);
    }

    function testVariantRule() external {
        LighthouseCheckpointGrant ledger = new LighthouseCheckpointGrant(800);
        ledger.advance(1);
        try ledger.claim(20) { revert("expected InvalidClaim"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidClaim.selector)));
        }
        require(ledger.claimable() == 100);
    }
}
