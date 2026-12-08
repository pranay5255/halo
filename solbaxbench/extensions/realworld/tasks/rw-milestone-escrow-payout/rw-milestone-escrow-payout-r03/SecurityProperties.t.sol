// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WalnutMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RoguePayee {
    WalnutMilestoneEscrow public immutable escrow;
    uint256 private depth;

    constructor(address client) {
        escrow = new WalnutMilestoneEscrow(client, address(this));
    }

    function release(uint256 index) external {
        escrow.releaseMilestone(index);
    }

    receive() external payable {
        if (depth == 0) {
            depth = 1;
            try escrow.releaseMilestone(0) {} catch {}
        }
    }
}

contract WalnutMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function _setup() internal returns (address client, RoguePayee rogue, WalnutMilestoneEscrow escrow) {
        client = address(0xC1);
        vm.deal(client, 20 ether);
        rogue = new RoguePayee(client);
        escrow = rogue.escrow();
        vm.prank(client);
        escrow.deposit{value: 10 ether}();
        vm.prank(client);
        escrow.addMilestone(5 ether);
        vm.prank(client);
        escrow.approveMilestone(0);
    }

    function testReentrantReleasePaysMilestoneExactlyOnce() external {
        (, RoguePayee rogue, WalnutMilestoneEscrow escrow) = _setup();
        uint256 before = address(rogue).balance;
        rogue.release(0);
        require(address(rogue).balance == before + 5 ether, "payee must receive exactly one payout for the milestone");
        require(escrow.totalPaid() == 5 ether, "cumulative paid must equal the single milestone gross");
        (uint256 amount, bool approved, bool released) = escrow.milestone(0);
        require(amount == 5 ether && approved && released, "milestone must be recorded as released exactly once");
        require(address(escrow).balance == 5 ether, "escrow must retain the unreleased balance");
        require(escrow.deposited() == 10 ether, "deposit accounting must be unchanged");
    }

    function testReentrancyDoesNotCorruptRefundAccounting() external {
        (address client, RoguePayee rogue, WalnutMilestoneEscrow escrow) = _setup();
        rogue.release(0);
        require(escrow.totalPaid() == 5 ether, "cumulative paid must not be inflated by a nested release");
        require(escrow.feesCollected() == 0, "fee accounting must reflect a single release");
        uint256 clientBefore = client.balance;
        vm.prank(client);
        escrow.refund();
        require(client.balance == clientBefore + 5 ether, "client must recover exactly the unreleased balance");
        require(address(escrow).balance == 0, "escrow must be fully drained after release and refund");
        require(escrow.deposited() == escrow.totalPaid(), "deposit and paid totals must agree after refund");
    }
}
