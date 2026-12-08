// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BeaconWithdrawalDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RejectingDepositor {
    function depositTo(BeaconWithdrawalDesk desk) external payable {
        desk.deposit{value: msg.value}();
    }
    function requestFrom(BeaconWithdrawalDesk desk, uint256 amount) external {
        desk.requestWithdrawal(amount);
    }
    receive() external payable { revert(); }
}

contract BeaconWithdrawalDeskFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorAppointed(address indexed account);
    event Deposited(address indexed account, uint256 amount);
    event WithdrawalRequested(address indexed account, uint256 amount);
    event WithdrawalCancelled(address indexed account, uint256 amount);
    event WithdrawalProcessed(address indexed account, uint256 amount);

    function testAppointmentAndRevocation() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        require(desk.admin() == address(this));
        require(desk.operator() == address(0));
        vm.expectEmit(true, false, false, true, address(desk));
        emit OperatorAppointed(address(0x1234));
        desk.appointOperator(address(0x1234));
        require(desk.operator() == address(0x1234));
        desk.appointOperator(address(0));
        require(desk.operator() == address(0));
    }

    function testDepositsByMultipleAccounts() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 3 ether);
        vm.deal(bob, 2 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Deposited(alice, 2 ether);
        vm.prank(alice);
        desk.deposit{value: 2 ether}();
        vm.prank(bob);
        desk.deposit{value: 1 ether}();
        require(desk.available(alice) == 2 ether);
        require(desk.available(bob) == 1 ether);
        require(address(desk).balance == 3 ether);
    }

    function testRequestAndCancel() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        vm.deal(address(this), 3 ether);
        desk.deposit{value: 3 ether}();
        vm.expectEmit(true, false, false, true, address(desk));
        emit WithdrawalRequested(address(this), 2 ether);
        desk.requestWithdrawal(2 ether);
        require(desk.available(address(this)) == 1 ether);
        require(desk.pending(address(this)) == 2 ether);
        vm.expectEmit(true, false, false, true, address(desk));
        emit WithdrawalCancelled(address(this), 2 ether);
        desk.cancelWithdrawal();
        require(desk.available(address(this)) == 3 ether);
        require(desk.pending(address(this)) == 0);
    }

    function testOperatorProcessesForDepositor() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        address alice = address(0xA11CE);
        address officer = address(0x0FF1);
        vm.deal(alice, 4 ether);
        vm.prank(alice);
        desk.deposit{value: 3 ether}();
        vm.prank(alice);
        desk.requestWithdrawal(2 ether);
        desk.appointOperator(officer);
        vm.expectEmit(true, false, false, true, address(desk));
        emit WithdrawalProcessed(alice, 2 ether);
        vm.prank(officer);
        desk.processWithdrawal(payable(alice));
        require(alice.balance == 3 ether);
        require(desk.pending(alice) == 0);
        require(desk.available(alice) == 1 ether);
        require(address(desk).balance == 1 ether);
    }

    function testZeroAndInsufficientCreditReverts() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.deposit();
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.requestWithdrawal(0);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        desk.requestWithdrawal(1);
        vm.expectRevert(IContract.NoPending.selector);
        desk.cancelWithdrawal();
    }

    function testPendingPreventsAnotherRequest() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        vm.deal(address(this), 2 ether);
        desk.deposit{value: 2 ether}();
        desk.requestWithdrawal(1 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.requestWithdrawal(0);
        vm.expectRevert(IContract.PendingExists.selector);
        desk.requestWithdrawal(2 ether);
        require(desk.pending(address(this)) == 1 ether);
        require(desk.available(address(this)) == 1 ether);
    }

    function testProcessingWithoutPendingReverts() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        desk.appointOperator(address(this));
        vm.expectRevert(IContract.NoPending.selector);
        desk.processWithdrawal(payable(address(0xA11CE)));
    }

    function testTransferFailureRestoresPending() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        RejectingDepositor recipient = new RejectingDepositor();
        vm.deal(address(this), 1 ether);
        recipient.depositTo{value: 1 ether}(desk);
        recipient.requestFrom(desk, 1 ether);
        desk.appointOperator(address(this));
        vm.expectRevert(IContract.TransferFailed.selector);
        desk.processWithdrawal(payable(address(recipient)));
        require(desk.pending(address(recipient)) == 1 ether);
        require(address(desk).balance == 1 ether);
    }

    function testNonAdminCannotAppoint() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        vm.prank(address(0xA11CE));
        vm.expectRevert(IContract.NotAdmin.selector);
        desk.appointOperator(address(0xA11CE));
    }
}
