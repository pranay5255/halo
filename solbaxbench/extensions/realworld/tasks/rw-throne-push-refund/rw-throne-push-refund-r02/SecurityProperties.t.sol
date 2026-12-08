// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {GildedThroneSeat} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract RogueSeatHolder {
    GildedThroneSeat private immutable seat;

    constructor(GildedThroneSeat seat_) {
        seat = seat_;
    }

    function requestBid() external payable {
        seat.requestBid{value: msg.value}();
    }

    function executeBid() external {
        seat.executeBid();
    }

    receive() external payable {
        revert("refusing incoming ETH");
    }
}

contract GildedThroneSeatPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testHolderThatRefusesPaymentCannotBlockLaterBids() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        address alice = address(0xA11CE);
        address carol = address(0xCA401);
        vm.deal(alice, 2 ether);
        vm.deal(carol, 4 ether);

        vm.prank(alice);
        seat.requestBid{value: 1 ether}();
        seat.executeBid();
        require(seat.holder() == alice);

        RogueSeatHolder rogue = new RogueSeatHolder(seat);
        vm.deal(address(rogue), 2 ether);
        rogue.requestBid{value: 2 ether}();
        rogue.executeBid();
        require(seat.holder() == address(rogue));
        require(seat.topBid() == 2 ether);

        vm.prank(carol);
        seat.requestBid{value: 3 ether}();
        seat.executeBid();

        require(seat.holder() == carol, "a new higher bid must always be able to take the seat");
        require(seat.topBid() == 3 ether, "top bid must advance to the new bid");
        require(seat.refundOf(address(rogue)) == 2 ether, "the ousted holder's refund must be recorded, not pushed");
        require(seat.refundOf(alice) == 1 ether, "the first holder's refund must remain recorded");
        require(address(seat).balance == seat.topBid() + seat.refundOf(address(rogue)) + seat.refundOf(alice), "contract must remain solvent");
    }
}
