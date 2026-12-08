// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TansyMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RoguePayee {
    TansyMilestoneEscrow private escrow;
    uint256 private immutable milestone;
    bool private entered;

    constructor(uint256 milestone_) {
        milestone = milestone_;
    }

    function bind(address escrow_) external {
        escrow = TansyMilestoneEscrow(escrow_);
    }

    receive() external payable {
        if (!entered) {
            entered = true;
            try escrow.executePayout(milestone) {} catch {}
        }
    }
}

contract TansyMilestoneEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant CLIENT = address(0xC11E);
    address private constant APPROVER = address(0xA99);

    function testReentrantPayoutPaysThePayeeExactlyOnce() external {
        RoguePayee payee = new RoguePayee(1);
        TansyMilestoneEscrow escrow = new TansyMilestoneEscrow(CLIENT, address(payee), APPROVER);
        payee.bind(address(escrow));

        vm.deal(CLIENT, 5 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 5 ether}();

        vm.prank(APPROVER);
        escrow.requestPayout(1, 2 ether);

        uint256 payeeBefore = address(payee).balance;
        escrow.executePayout(1);

        require(
            address(payee).balance == payeeBefore + 2 ether,
            "payee must receive the milestone amount exactly once"
        );
        require(escrow.releasedTotal() == 2 ether, "released total must equal the single milestone amount");
        require(escrow.unreleasedBalance() == 3 ether, "unreleased balance must reflect a single payout");
        require(escrow.isReleased(1), "milestone must be marked released");
        (bool exists, ) = escrow.pendingPayout(1);
        require(!exists, "pending request must be cleared");
        require(address(escrow).balance == 3 ether, "escrow must retain the unreleased balance");
        require(
            address(escrow).balance == escrow.totalDeposited() - escrow.releasedTotal(),
            "escrow must remain solvent"
        );
    }

    function testReentrantPayoutCannotDoubleCountAcrossMilestones() external {
        RoguePayee payee = new RoguePayee(1);
        TansyMilestoneEscrow escrow = new TansyMilestoneEscrow(CLIENT, address(payee), APPROVER);
        payee.bind(address(escrow));

        vm.deal(CLIENT, 4 ether);
        vm.prank(CLIENT);
        escrow.deposit{value: 4 ether}();

        vm.prank(APPROVER);
        escrow.requestPayout(1, 4 ether);
        escrow.executePayout(1);

        require(escrow.releasedTotal() == 4 ether, "full deposit may be released only once");
        require(escrow.unreleasedBalance() == 0, "no balance may remain unreleased after a full payout");
        require(address(escrow).balance == 0, "escrow must be empty after paying out the full deposit once");
        require(address(payee).balance == 4 ether, "payee must hold exactly the deposited amount");
    }
}
