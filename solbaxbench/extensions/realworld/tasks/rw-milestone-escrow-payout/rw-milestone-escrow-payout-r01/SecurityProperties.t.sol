// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {SorrelMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
}

contract RoguePayee {
    SorrelMilestoneEscrow private escrow;
    uint256 private immutable milestoneId;
    uint256 private depth;

    constructor(uint256 milestoneId_) {
        milestoneId = milestoneId_;
    }

    function arm(SorrelMilestoneEscrow escrow_) external {
        escrow = escrow_;
    }

    function trigger() external {
        escrow.releaseMilestone(milestoneId);
    }

    receive() external payable {
        if (depth == 0) {
            depth = 1;
            try escrow.releaseMilestone(milestoneId) {} catch {}
        }
    }
}

contract SorrelMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testReentrantReleasePaysMilestoneExactlyOnce() external {
        RoguePayee payee = new RoguePayee(0);
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(payee));
        vm.deal(address(this), 5 ether);
        escrow.contribute{value: 5 ether}();
        escrow.addMilestone(2 ether);
        escrow.approveMilestone(0);

        payee.arm(escrow);
        uint256 before = address(payee).balance;
        payee.trigger();

        require(
            address(payee).balance == before + 2 ether,
            "payee must receive the milestone amount exactly once"
        );
        require(escrow.milestoneReleased(0), "milestone must end up marked released");
        require(escrow.totalReleased() == 2 ether, "released tally must equal the single milestone amount");
        require(
            address(escrow).balance == escrow.totalContributed() - escrow.totalReleased(),
            "escrow must remain solvent"
        );
    }

    function testReentrantReleaseCannotInflateReleasedTally() external {
        RoguePayee payee = new RoguePayee(0);
        SorrelMilestoneEscrow escrow = new SorrelMilestoneEscrow(address(payee));
        vm.deal(address(this), 4 ether);
        escrow.contribute{value: 4 ether}();
        escrow.addMilestone(1 ether);
        escrow.approveMilestone(0);

        payee.arm(escrow);
        payee.trigger();

        require(escrow.totalReleased() == 1 ether, "released tally must not be doubled by re-entry");
        require(address(escrow).balance == 3 ether, "escrow must keep the unreleased remainder");
    }
}
