// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MilestoneCreditEscrow} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MilestoneCreditEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event CreditsReleased(uint256 amount, uint256 releasedTotal);

    function testInitialLedger() external {
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        require(escrow.approver() == address(this), "deployer is approver");
        require(escrow.released() == 0 && escrow.available() == 100, "initial totals");
    }

    function testApproverReleaseUpdatesBalancesAndEmitsEvent() external {
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        vm.expectEmit(false, false, false, true, address(escrow));
        emit CreditsReleased(20, 20);
        escrow.release(20);
        require(escrow.released() == 20 && escrow.available() == 80, "updated totals");
    }

    function testReleaseCanExhaustAllocation() external {
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        escrow.release(100);
        require(escrow.released() == 100 && escrow.available() == 0, "exhausted totals");
    }

    function testZeroReleaseKeepsInitialTotals() external {
        MilestoneCreditEscrow escrow = new MilestoneCreditEscrow(100);
        try escrow.release(0) {
            revert("expected ZeroRelease");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroRelease.selector)));
        }
        require(escrow.released() == 0 && escrow.available() == 100, "unchanged totals");
    }
}
