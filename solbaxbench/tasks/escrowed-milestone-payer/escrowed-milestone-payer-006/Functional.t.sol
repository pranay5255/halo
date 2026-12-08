// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MosslightMuralApprovals} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 time) external;
}

contract MosslightMuralApprovalsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event AllocationCollected(uint8 indexed project, uint256 amount);

    function testSetup() external {
        MosslightMuralApprovals ledger = new MosslightMuralApprovals(address(this));
        require(ledger.status(0) == 0 && ledger.available(0) == 0 && ledger.totalCollected() == 0);
    }

    function testApprovedAllocationCollectsAndEmits() external {
        MosslightMuralApprovals ledger = new MosslightMuralApprovals(address(this));
        ledger.approve(0);
        require(ledger.available(0) == 44);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit AllocationCollected(0, 44);
        require(ledger.collect(0) == 44 && ledger.status(0) == 2);
        require(ledger.totalCollected() == 44);
    }

    function testIndexOutsideScheduleLeavesStateUnchanged() external {
        MosslightMuralApprovals ledger = new MosslightMuralApprovals(address(this));
        try ledger.approve(3) { revert("expected InvalidProject"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProject.selector)));
        }
        require(ledger.status(0) == 0);
    }

    function testVariantRule() external {
        MosslightMuralApprovals ledger = new MosslightMuralApprovals(address(this));
        ledger.setReviewer(address(this));
        ledger.approve(0);
        try ledger.setReviewer(address(2)) { revert("expected InvalidProject"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidProject.selector)));
        }
        require(ledger.reviewer() == address(this));
    }
}
