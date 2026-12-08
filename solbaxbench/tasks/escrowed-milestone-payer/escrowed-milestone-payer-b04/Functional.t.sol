// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FennelMilestoneEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingBeneficiary {
    function collect(FennelMilestoneEscrow escrow, uint256 id) external {
        escrow.collect(id);
    }
    receive() external payable { revert(); }
}

contract FennelMilestoneFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xB01);
    address private constant PAYEE = address(0xB02);
    address private constant OTHER = address(0xB03);

    event OperatorSet(address indexed operator);
    event Funded(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event Accepted(uint256 indexed id);
    event Collected(uint256 indexed id, address indexed beneficiary, uint256 amount);

    function testRolesAndOperatorChange() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        require(escrow.admin() == address(this));
        require(escrow.operator() == OP);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit OperatorSet(OTHER);
        escrow.setOperator(OTHER);
        require(escrow.operator() == OTHER);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        escrow.setOperator(OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        escrow.setOperator(address(0));
    }

    function testFundingAndAcceptanceEvents() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit Funded(7, PAYEE, 2 ether);
        escrow.fund{value: 2 ether}(7, PAYEE);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Accepted(7);
        vm.prank(OP);
        escrow.accept(7);
        (address beneficiary, uint256 amount, bool accepted, bool paid) = escrow.milestone(7);
        require(beneficiary == PAYEE && amount == 2 ether && accepted && !paid);
    }

    function testCollectionAndSeparateMilestones() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        vm.deal(address(this), 3 ether);
        vm.deal(PAYEE, 0);
        escrow.fund{value: 1 ether}(1, PAYEE);
        escrow.fund{value: 2 ether}(2, OTHER);
        vm.prank(OP);
        escrow.accept(1);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit Collected(1, PAYEE, 1 ether);
        vm.prank(PAYEE);
        escrow.collect(1);
        require(PAYEE.balance == 1 ether && address(escrow).balance == 2 ether);
        (,, bool accepted, bool paid) = escrow.milestone(1);
        require(accepted && paid);
        (address beneficiary, uint256 amount, bool secondAccepted, bool secondPaid) = escrow.milestone(2);
        require(beneficiary == OTHER && amount == 2 ether && !secondAccepted && !secondPaid);
        vm.expectRevert(IContract.AlreadyPaid.selector);
        vm.prank(PAYEE);
        escrow.collect(1);
    }

    function testFundingValidation() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        vm.deal(address(this), 3 ether);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OTHER);
        escrow.fund(1, address(0));
        vm.expectRevert(IContract.ZeroAddress.selector);
        escrow.fund(1, address(0));
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.fund(1, PAYEE);
        escrow.fund{value: 1 ether}(1, PAYEE);
        vm.expectRevert(IContract.AlreadyExists.selector);
        escrow.fund{value: 1 ether}(1, OTHER);
    }

    function testAcceptanceRoleAndState() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        vm.deal(address(this), 1 ether);
        escrow.fund{value: 1 ether}(4, PAYEE);
        vm.expectRevert(IContract.Unauthorized.selector);
        escrow.accept(4);
        vm.expectRevert(IContract.NotFound.selector);
        vm.prank(OP);
        escrow.accept(5);
        vm.prank(OP);
        escrow.accept(4);
        vm.expectRevert(IContract.AlreadyAccepted.selector);
        vm.prank(OP);
        escrow.accept(4);
        escrow.setOperator(OTHER);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        escrow.accept(4);
    }

    function testCollectionValidation() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        vm.deal(address(this), 1 ether);
        escrow.fund{value: 1 ether}(9, PAYEE);
        vm.expectRevert(IContract.NotFound.selector);
        escrow.collect(10);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OTHER);
        escrow.collect(9);
        vm.expectRevert(IContract.NotAccepted.selector);
        vm.prank(PAYEE);
        escrow.collect(9);
        (address beneficiary, uint256 amount, bool accepted, bool paid) = escrow.milestone(10);
        require(beneficiary == address(0) && amount == 0 && !accepted && !paid);
    }

    function testTransferFailureKeepsMilestoneUnpaid() external {
        FennelMilestoneEscrow escrow = new FennelMilestoneEscrow(OP);
        RejectingBeneficiary recipient = new RejectingBeneficiary();
        vm.deal(address(this), 1 ether);
        escrow.fund{value: 1 ether}(1, address(recipient));
        vm.prank(OP);
        escrow.accept(1);
        vm.expectRevert(IContract.TransferFailed.selector);
        recipient.collect(escrow, 1);
        (,, bool accepted, bool paid) = escrow.milestone(1);
        require(accepted && !paid && address(escrow).balance == 1 ether);
    }

    function testZeroInitialOperator() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new FennelMilestoneEscrow(address(0));
    }
}
