// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TundraMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract RoguePayee {
    TundraMilestoneEscrow private escrow;
    uint256 public reentryCount;
    uint256 public constant ATTACK_ID = 0;

    function setEscrow(TundraMilestoneEscrow escrow_) external {
        escrow = escrow_;
    }

    function requestRelease(uint256 id) external {
        escrow.requestRelease(id);
    }

    function execute(uint256 id) external {
        escrow.executeRelease(id);
    }

    receive() external payable {
        reentryCount += 1;
        if (reentryCount == 1) {
            try escrow.executeRelease(ATTACK_ID) {} catch {}
        }
    }
}

contract TundraMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant CLIENT = address(0xC11E17);

    function setup() internal returns (TundraMilestoneEscrow, RoguePayee) {
        RoguePayee rogue = new RoguePayee();
        TundraMilestoneEscrow e = new TundraMilestoneEscrow(CLIENT, address(rogue));
        rogue.setEscrow(e);
        vm.deal(CLIENT, 20 ether);
        vm.prank(CLIENT);
        e.deposit{value: 10 ether}();
        vm.prank(CLIENT);
        e.addMilestone(3 ether);
        vm.prank(CLIENT);
        e.addMilestone(3 ether);
        vm.prank(CLIENT);
        e.approveMilestone(0);
        vm.prank(CLIENT);
        e.approveMilestone(1);
        vm.prank(address(rogue));
        e.requestRelease(0);
        vm.warp(block.timestamp + 1 days + 1);
        return (e, rogue);
    }

    function testReentrantReleasePaysPayeeExactlyOnce() external {
        (TundraMilestoneEscrow e, RoguePayee rogue) = setup();
        uint256 before = address(rogue).balance;
        rogue.execute(0);
        require(
            address(rogue).balance == before + 3 ether,
            "payee must receive the milestone amount exactly once"
        );
        require(rogue.reentryCount() >= 1, "the reentry hook must have fired");
        (uint256 amount, bool approved, bool released) = e.milestoneInfo(0);
        require(amount == 3 ether && approved && released, "milestone must be marked released");
        require(e.deposited() == 7 ether, "deposited must drop by exactly one milestone amount");
        require(e.reserved() == 3 ether, "only the released milestone leaves the reserved total");
        require(e.releaseReadyAt(0) == 0, "release request must be cleared");
    }

    function testVaultStaysSolventAfterReentrantRelease() external {
        (TundraMilestoneEscrow e, RoguePayee rogue) = setup();
        rogue.execute(0);
        require(
            address(e).balance == 7 ether,
            "escrow must retain every wei except the single released milestone amount"
        );
        require(
            address(e).balance == e.deposited(),
            "escrow must hold exactly its recorded deposited balance"
        );
        require(e.refundable() == 4 ether, "remaining balance must stay refundable to the client");
    }
}
