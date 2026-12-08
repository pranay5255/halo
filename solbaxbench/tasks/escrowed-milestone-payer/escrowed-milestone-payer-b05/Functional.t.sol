// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GraniteMilestonePayer} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingPayee {
    function collect(GraniteMilestonePayer payer, uint256 id) external {
        payer.claim(id);
    }
    receive() external payable { revert(); }
}

contract GraniteMilestonePayerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OFFICER = address(0x1234);
    address private constant PAYEE = address(0x5678);
    event OperatorSet(address indexed account);
    event Opened(uint256 indexed id, address indexed payee, uint256 amount);
    event Accepted(uint256 indexed id);
    event Paid(uint256 indexed id, address indexed payee, uint256 amount);

    function testRolesAndOperatorEvent() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        require(p.admin() == address(this) && p.operator() == address(0));
        vm.expectEmit(true, false, false, true, address(p));
        emit OperatorSet(OFFICER);
        p.setOperator(OFFICER);
        require(p.operator() == OFFICER);
        p.setOperator(address(0));
        require(p.operator() == address(0));
    }

    function testOpenEmitsAndRecords() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        vm.deal(address(this), 3 ether);
        vm.expectEmit(true, true, false, true, address(p));
        emit Opened(7, PAYEE, 2 ether);
        p.open{value: 2 ether}(7, PAYEE);
        (address recipient, uint256 amount, bool accepted, bool paid) = p.milestone(7);
        require(recipient == PAYEE && amount == 2 ether && !accepted && !paid);
        (recipient, amount, accepted, paid) = p.milestone(8);
        require(recipient == address(0) && amount == 0 && !accepted && !paid);
    }

    function testAcceptAndClaim() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        vm.deal(address(this), 2 ether);
        vm.deal(PAYEE, 0);
        p.setOperator(OFFICER);
        p.open{value: 2 ether}(1, PAYEE);
        vm.expectEmit(true, false, false, true, address(p));
        emit Accepted(1);
        vm.prank(OFFICER);
        p.accept(1);
        vm.expectEmit(true, true, false, true, address(p));
        emit Paid(1, PAYEE, 2 ether);
        vm.prank(PAYEE);
        p.claim(1);
        require(PAYEE.balance == 2 ether && address(p).balance == 0);
        (,, bool accepted, bool paid) = p.milestone(1);
        require(accepted && paid);
    }

    function testIndependentMilestones() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        address other = address(0x9876);
        vm.deal(address(this), 3 ether);
        vm.deal(other, 0);
        p.setOperator(OFFICER);
        p.open{value: 1 ether}(1, PAYEE);
        p.open{value: 2 ether}(2, other);
        vm.prank(OFFICER);
        p.accept(2);
        vm.prank(other);
        p.claim(2);
        require(other.balance == 2 ether && address(p).balance == 1 ether);
        (,, bool accepted, bool paid) = p.milestone(1);
        require(!accepted && !paid);
    }

    function testOpenValidation() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        vm.deal(address(this), 2 ether);
        vm.expectRevert(IContract.ZeroPayee.selector);
        p.open{value: 1}(1, address(0));
        vm.expectRevert(IContract.ZeroAmount.selector);
        p.open(1, PAYEE);
        p.open{value: 1}(1, PAYEE);
        vm.expectRevert(IContract.AlreadyOpened.selector);
        p.open{value: 1}(1, PAYEE);
    }

    function testAcceptanceAndClaimValidation() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        vm.deal(address(this), 1 ether);
        p.setOperator(OFFICER);
        vm.expectRevert(IContract.UnknownMilestone.selector);
        vm.prank(OFFICER);
        p.accept(4);
        vm.expectRevert(IContract.UnknownMilestone.selector);
        p.claim(4);
        p.open{value: 1 ether}(4, PAYEE);
        vm.expectRevert(IContract.NotPayee.selector);
        p.claim(4);
        vm.expectRevert(IContract.NotAccepted.selector);
        vm.prank(PAYEE);
        p.claim(4);
        vm.prank(OFFICER);
        p.accept(4);
        vm.expectRevert(IContract.AlreadyAccepted.selector);
        vm.prank(OFFICER);
        p.accept(4);
        vm.prank(PAYEE);
        p.claim(4);
        vm.expectRevert(IContract.AlreadyPaid.selector);
        vm.prank(PAYEE);
        p.claim(4);
    }

    function testAdminGatesOpening() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        vm.deal(OFFICER, 1 ether);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(OFFICER);
        p.open{value: 1 ether}(1, PAYEE);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(OFFICER);
        p.setOperator(OFFICER);
    }

    function testRejectedTransferRestoresEntry() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        RejectingPayee recipient = new RejectingPayee();
        vm.deal(address(this), 1 ether);
        p.setOperator(OFFICER);
        p.open{value: 1 ether}(3, address(recipient));
        vm.prank(OFFICER);
        p.accept(3);
        vm.expectRevert(IContract.TransferFailed.selector);
        recipient.collect(p, 3);
        (,, bool accepted, bool paid) = p.milestone(3);
        require(accepted && !paid && address(p).balance == 1 ether);
    }
}
