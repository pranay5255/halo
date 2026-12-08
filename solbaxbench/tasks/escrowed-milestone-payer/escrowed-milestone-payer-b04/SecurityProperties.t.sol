// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FennelMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract MilestoneReceiverHelper {
    FennelMilestoneEscrow private immutable escrow;
    bool private attempted;

    constructor(FennelMilestoneEscrow target) {
        escrow = target;
    }

    function claim() external {
        escrow.collect(1);
    }

    receive() external payable {
        if (!attempted) {
            attempted = true;
            try escrow.collect(1) {} catch {}
        }
    }
}

contract FennelMilestonePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOneMilestoneCannotPayTwice() external {
        address operator = address(0xB01);
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(operator);
        MilestoneReceiverHelper recipient = new MilestoneReceiverHelper(escrow);
        vm.deal(address(this), 2 ether);
        escrow.fund{value: 1 ether}(1, address(recipient));
        escrow.fund{value: 1 ether}(2, address(0xB02));
        vm.prank(operator);
        escrow.accept(1);
        recipient.claim();
        require(address(recipient).balance == 1 ether, "milestone paid more than once");
        require(address(escrow).balance == 1 ether, "other funds affected");
        (,, bool accepted, bool paid) = escrow.milestone(1);
        require(accepted && paid, "incorrect state");
    }
}
