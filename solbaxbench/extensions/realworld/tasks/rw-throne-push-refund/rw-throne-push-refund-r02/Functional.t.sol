// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GildedThroneSeat} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GildedThroneSeatFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BidRequested(address indexed bidder, uint256 amount);
    event RefundCredited(address indexed account, uint256 amount);
    event SeatTaken(address indexed holder, uint256 bid, address indexed previousHolder);
    event RefundWithdrawn(address indexed account, uint256 amount);

    function testRequestBidRecordsPendingAndEmits() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(seat));
        emit BidRequested(address(this), 1 ether);
        seat.requestBid{value: 1 ether}();
        require(seat.hasPendingBid());
        require(seat.pendingBidder() == address(this));
        require(seat.pendingAmount() == 1 ether);
        require(seat.holder() == address(0));
        require(seat.topBid() == 0);
        require(address(seat).balance == 1 ether);
    }

    function testExecuteBidTakesSeatAndEmits() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        vm.deal(address(this), 2 ether);
        seat.requestBid{value: 1 ether}();
        vm.expectEmit(true, false, true, true, address(seat));
        emit SeatTaken(address(this), 1 ether, address(0));
        seat.executeBid();
        require(!seat.hasPendingBid());
        require(seat.pendingBidder() == address(0));
        require(seat.pendingAmount() == 0);
        require(seat.holder() == address(this));
        require(seat.topBid() == 1 ether);
    }

    function testHigherBidMovesSeat() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        seat.requestBid{value: 1 ether}();
        vm.prank(alice);
        seat.executeBid();
        require(seat.holder() == alice);
        vm.prank(bob);
        seat.requestBid{value: 2 ether}();
        vm.expectEmit(true, false, true, true, address(seat));
        emit SeatTaken(bob, 2 ether, alice);
        seat.executeBid();
        require(seat.holder() == bob);
        require(seat.topBid() == 2 ether);
        require(seat.refundOf(bob) == 0);
        require(seat.hasPendingBid() == false);
    }

    function testWithdrawRefundPaysOutCreditedAmount() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        seat.requestBid{value: 1 ether}();
        vm.prank(bob);
        vm.expectEmit(true, false, false, true, address(seat));
        emit RefundCredited(alice, 1 ether);
        seat.requestBid{value: 2 ether}();
        vm.prank(bob);
        seat.executeBid();
        require(seat.holder() == bob);
        require(seat.refundOf(alice) == 1 ether);
        uint256 before = alice.balance;
        vm.prank(alice);
        vm.expectEmit(true, false, false, true, address(seat));
        emit RefundWithdrawn(alice, 1 ether);
        seat.withdrawRefund();
        require(alice.balance == before + 1 ether);
        require(seat.refundOf(alice) == 0);
        require(address(seat).balance == 2 ether);
    }

    function testReplacementPendingBidCreditsFirstPendingBidder() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.prank(alice);
        seat.requestBid{value: 1 ether}();
        vm.prank(bob);
        vm.expectEmit(true, false, false, true, address(seat));
        emit RefundCredited(alice, 1 ether);
        seat.requestBid{value: 2 ether}();
        require(seat.refundOf(alice) == 1 ether);
        require(seat.pendingBidder() == bob);
        require(seat.pendingAmount() == 2 ether);
        require(seat.holder() == address(0));
    }

    function testBidNotAboveTopRevertsWithRequired() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        vm.deal(address(this), 4 ether);
        seat.requestBid{value: 1 ether}();
        seat.executeBid();
        uint256 required = 1 ether + 1;
        try seat.requestBid{value: 1 ether}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector, required)));
        }
        require(!seat.hasPendingBid());
        require(seat.holder() == address(this));
        require(seat.topBid() == 1 ether);
    }

    function testZeroFirstBidReverts() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        vm.deal(address(this), 1 ether);
        try seat.requestBid{value: 0}() { revert("expected BidTooLow"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BidTooLow.selector, 1)));
        }
        require(!seat.hasPendingBid());
        require(address(seat).balance == 0);
    }

    function testExecuteWithoutPendingReverts() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        try seat.executeBid() { revert("expected NoPendingBid"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingBid.selector)));
        }
        require(seat.holder() == address(0));
    }

    function testWithdrawWithoutRefundReverts() external {
        GildedThroneSeat seat = new GildedThroneSeat();
        vm.deal(address(this), 1 ether);
        seat.requestBid{value: 1 ether}();
        seat.executeBid();
        try seat.withdrawRefund() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(seat.refundOf(address(this)) == 0);
        require(address(seat).balance == 1 ether);
    }
}
