// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LindenTriplePaymentDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract LindenTriplePaymentDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant A = address(0xA1);
    address private constant B = address(0xB2);
    address private constant C = address(0xC3);

    event Funded(address indexed sender, uint256 amount);
    event Requested(address indexed recipient, uint256 amount);
    event Executed(address indexed recipient, uint256 amount);

    function testFundingSplitsRemainderAndEmits() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.deal(address(this), 11);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Funded(address(this), 11);
        desk.fund{value: 11}();
        require(desk.recipient(0) == A && desk.recipient(1) == B && desk.recipient(2) == C);
        require(desk.creditOf(A) == 5 && desk.creditOf(B) == 3 && desk.creditOf(C) == 3);
        require(address(desk).balance == 11);
    }

    function testRequestAndExecutionByAnotherActor() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.deal(address(this), 9);
        desk.fund{value: 9}();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Requested(B, 3);
        vm.prank(B);
        desk.request();
        require(desk.creditOf(B) == 0 && desk.pendingOf(B) == 3);
        uint256 beforeBalance = B.balance;
        vm.expectEmit(true, false, false, true, address(desk));
        emit Executed(B, 3);
        vm.prank(C);
        desk.execute(B);
        require(B.balance == beforeBalance + 3 && desk.pendingOf(B) == 0);
        require(address(desk).balance == 6);
    }

    function testFundingWhilePendingAndSecondRequest() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.deal(address(this), 12);
        desk.fund{value: 6}();
        vm.prank(A);
        desk.request();
        desk.fund{value: 6}();
        require(desk.pendingOf(A) == 2 && desk.creditOf(A) == 2);
        vm.prank(A);
        vm.expectRevert(IContract.AlreadyPending.selector);
        desk.request();
        desk.execute(A);
        vm.prank(A);
        desk.request();
        require(desk.pendingOf(A) == 2 && desk.creditOf(A) == 0);
    }

    function testMultipleSendersAndRecipients() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        address sender = address(0xD4);
        vm.deal(address(this), 3);
        vm.deal(sender, 4);
        desk.fund{value: 3}();
        vm.prank(sender);
        desk.fund{value: 4}();
        require(desk.creditOf(A) == 3 && desk.creditOf(B) == 2 && desk.creditOf(C) == 2);
        vm.prank(B);
        desk.request();
        vm.prank(C);
        desk.request();
        desk.execute(C);
        desk.execute(B);
        require(desk.pendingOf(B) == 0 && desk.pendingOf(C) == 0);
        require(address(desk).balance == 3);
    }

    function testZeroFundingAndMissingCredit() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.fund();
        vm.prank(A);
        vm.expectRevert(IContract.NoCredit.selector);
        desk.request();
        vm.expectRevert(IContract.NoPending.selector);
        desk.execute(A);
    }

    function testInvalidRecipientsAndIndex() external {
        vm.expectRevert(IContract.InvalidRecipients.selector);
        new LindenTriplePaymentDesk(address(0), B, C);
        vm.expectRevert(IContract.InvalidRecipients.selector);
        new LindenTriplePaymentDesk(A, A, C);
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.expectRevert(IContract.InvalidIndex.selector);
        desk.recipient(3);
    }

    function testSmallFundingAndNonRecipient() external {
        LindenTriplePaymentDesk desk = new LindenTriplePaymentDesk(A, B, C);
        vm.deal(address(this), 2);
        desk.fund{value: 2}();
        require(desk.creditOf(A) == 2 && desk.creditOf(B) == 0 && desk.creditOf(C) == 0);
        vm.expectRevert(IContract.NoCredit.selector);
        desk.request();
        vm.prank(B);
        vm.expectRevert(IContract.NoCredit.selector);
        desk.request();
    }
}
