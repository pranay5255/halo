// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BriarBudgetDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RefusingRecipient {
    receive() external payable { revert(); }
}

contract BriarBudgetDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed sender, uint256 amount);
    event OperatorAppointed(address indexed account);
    event AllowanceSet(address indexed recipient, uint256 amount);
    event Paid(address indexed recipient, uint256 amount);

    function testInitialRolesAndAppointment() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address officer = address(0x1234);
        require(desk.administrator() == address(this));
        require(desk.operator() == address(0));
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorAppointed(officer);
        desk.appoint(officer);
        require(desk.operator() == officer);
        desk.appoint(address(0));
        require(desk.operator() == address(0));
    }

    function testDepositFromAnotherActor() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address donor = address(0xD001);
        vm.deal(donor, 3 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(donor, 2 ether);
        vm.prank(donor);
        desk.deposit{value: 2 ether}();
        require(desk.balance() == 2 ether);
    }

    function testAllowanceReplacementAndEvent() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address recipient = address(0xBEEF);
        vm.expectEmit(true, false, false, true, address(desk));
        emit AllowanceSet(recipient, 5 ether);
        desk.setAllowance(recipient, 5 ether);
        require(desk.allowanceOf(recipient) == 5 ether);
        desk.setAllowance(recipient, 2 ether);
        require(desk.allowanceOf(recipient) == 2 ether);
        desk.setAllowance(recipient, 0);
        require(desk.allowanceOf(recipient) == 0);
    }

    function testOperatorPaysWithinAllowance() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address officer = address(0x1234);
        address payable recipient = payable(address(0xBEEF));
        vm.deal(address(this), 4 ether);
        vm.deal(recipient, 0);
        desk.deposit{value: 4 ether}();
        desk.appoint(officer);
        desk.setAllowance(recipient, 3 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Paid(recipient, 2 ether);
        vm.prank(officer);
        desk.pay(recipient, 2 ether);
        require(recipient.balance == 2 ether);
        require(desk.balance() == 2 ether);
        require(desk.allowanceOf(recipient) == 1 ether);
        vm.prank(officer);
        desk.pay(recipient, 1 ether);
        require(desk.allowanceOf(recipient) == 0);
    }

    function testZeroInputsRevert() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.deposit();
        vm.expectRevert(IContract.ZeroRecipient.selector);
        desk.setAllowance(address(0), 1);
        desk.appoint(address(this));
        vm.expectRevert(IContract.ZeroRecipient.selector);
        desk.pay(payable(address(0)), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.pay(payable(address(0xBEEF)), 0);
    }

    function testPaymentLimitsAndCheckOrder() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address payable recipient = payable(address(0xBEEF));
        desk.appoint(address(this));
        desk.setAllowance(recipient, 2 ether);
        vm.expectRevert(IContract.AllowanceExceeded.selector);
        desk.pay(recipient, 3 ether);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        desk.pay(recipient, 2 ether);
        require(desk.allowanceOf(recipient) == 2 ether);
    }

    function testTransferRejectionRestoresAllowance() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        RefusingRecipient recipient = new RefusingRecipient();
        vm.deal(address(this), 1 ether);
        desk.deposit{value: 1 ether}();
        desk.appoint(address(this));
        desk.setAllowance(address(recipient), 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.pay(payable(address(recipient)), 1 ether);
        require(desk.allowanceOf(address(recipient)) == 1 ether);
        require(desk.balance() == 1 ether);
    }

    function testRoleChecksForAppointmentAndPayment() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address outsider = address(0xCAFE);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdministrator.selector);
        desk.appoint(outsider);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotOperator.selector);
        desk.pay(payable(outsider), 1);
    }
}
