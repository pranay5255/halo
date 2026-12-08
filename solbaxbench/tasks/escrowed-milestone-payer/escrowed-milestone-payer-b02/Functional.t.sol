// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowStageEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RefusingPayee {
    function requestPayment(WillowStageEscrow escrow, uint256 id) external {
        escrow.request(id);
    }
    receive() external payable { revert(); }
}

contract WillowStageEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant PAYEE = address(0xBEEF);
    event Funded(uint256 indexed id, uint256 amount);
    event Requested(uint256 indexed id);
    event Paid(uint256 indexed id, address indexed payee, uint256 amount);

    function testRolesAndInitialStage() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        require(escrow.client() == address(this));
        require(escrow.payee() == PAYEE);
        (uint256 amount, uint8 status) = escrow.milestone(42);
        require(amount == 0 && status == 0);
    }

    function testCompleteMilestoneAndEvents() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        vm.deal(address(this), 3 ether);
        vm.deal(PAYEE, 0);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Funded(7, 2 ether);
        escrow.fund{value: 2 ether}(7);
        (uint256 amount, uint8 status) = escrow.milestone(7);
        require(amount == 2 ether && status == 1);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Requested(7);
        vm.prank(PAYEE);
        escrow.request(7);
        (amount, status) = escrow.milestone(7);
        require(amount == 2 ether && status == 2);
        vm.expectEmit(true, true, false, true, address(escrow));
        emit Paid(7, PAYEE, 2 ether);
        escrow.execute(7);
        (amount, status) = escrow.milestone(7);
        require(amount == 2 ether && status == 3);
        require(PAYEE.balance == 2 ether && address(escrow).balance == 0);
    }

    function testSeparateMilestones() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        vm.deal(address(this), 5 ether);
        vm.deal(PAYEE, 0);
        escrow.fund{value: 1 ether}(1);
        escrow.fund{value: 3 ether}(2);
        vm.prank(PAYEE);
        escrow.request(2);
        escrow.execute(2);
        (uint256 amount, uint8 status) = escrow.milestone(1);
        require(amount == 1 ether && status == 1);
        (amount, status) = escrow.milestone(2);
        require(amount == 3 ether && status == 3);
        require(PAYEE.balance == 3 ether && address(escrow).balance == 1 ether);
    }

    function testZeroPayeeReverts() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new WillowStageEscrow(payable(address(0)));
    }

    function testZeroAndDuplicateFunding() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        vm.deal(address(this), 3 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.fund(1);
        escrow.fund{value: 1 ether}(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        escrow.fund(1);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.fund{value: 1 ether}(1);
    }

    function testStatusTransitionsRejectOutOfOrderCalls() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        vm.deal(address(this), 1 ether);
        vm.prank(PAYEE);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.request(1);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.execute(1);
        escrow.fund{value: 1 ether}(1);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.execute(1);
        vm.prank(PAYEE);
        escrow.request(1);
        vm.prank(PAYEE);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.request(1);
        escrow.execute(1);
        vm.expectRevert(IContract.WrongStatus.selector);
        escrow.execute(1);
    }

    function testClientOnlyFundingAndExecution() external {
        WillowStageEscrow escrow = new WillowStageEscrow(payable(PAYEE));
        address other = address(0xCAFE);
        vm.deal(other, 1 ether);
        vm.prank(other);
        vm.expectRevert(IContract.NotClient.selector);
        escrow.fund{value: 1 ether}(3);
        vm.prank(other);
        vm.expectRevert(IContract.NotClient.selector);
        escrow.execute(3);
    }

    function testTransferFailurePreservesRequest() external {
        RefusingPayee recipient = new RefusingPayee();
        WillowStageEscrow escrow = new WillowStageEscrow(payable(address(recipient)));
        vm.deal(address(this), 1 ether);
        escrow.fund{value: 1 ether}(9);
        recipient.requestPayment(escrow, 9);
        vm.expectRevert(IContract.TransferFailed.selector);
        escrow.execute(9);
        (uint256 amount, uint8 status) = escrow.milestone(9);
        require(amount == 1 ether && status == 2);
        require(address(escrow).balance == 1 ether);
    }
}
