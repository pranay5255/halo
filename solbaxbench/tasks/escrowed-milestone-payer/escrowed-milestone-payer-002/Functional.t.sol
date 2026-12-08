// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LanternStageAllocations} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract LanternStageAllocationsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event AllocationCollected(uint8 indexed project, uint256 amount);

    function testSetup() external {
        LanternStageAllocations ledger = new LanternStageAllocations(address(this));
        require(ledger.status(0) == 0 && ledger.available(0) == 0 && ledger.totalCollected() == 0);
    }

    function testApprovedAllocationCollectsAndEmits() external {
        LanternStageAllocations ledger = new LanternStageAllocations(address(this));
        ledger.approve(0);
        require(ledger.available(0) == 28);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit AllocationCollected(0, 28);
        require(ledger.collect(0) == 28 && ledger.status(0) == 2);
        require(ledger.totalCollected() == 28);
    }

    function testIndexOutsideScheduleLeavesStateUnchanged() external {
        LanternStageAllocations ledger = new LanternStageAllocations(address(this));
        try ledger.approve(3) { revert("expected InvalidProject"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProject.selector)));
        }
        require(ledger.status(0) == 0);
    }

    function testVariantRule() external {
        LanternStageAllocations ledger = new LanternStageAllocations(address(this));
        try ledger.approve(1) { revert("expected InvalidProject"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProject.selector)));
        }
        ledger.approve(0);
        ledger.approve(1);
        require(ledger.status(1) == 1);
    }
}
