// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowExitLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract RejectingRecipient {
    receive() external payable { revert(); }
}

contract WillowExitLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed owner, uint256 amount);
    event ExitRequested(address indexed owner, address indexed recipient, uint256 amount);
    event ExitExecuted(address indexed owner, address indexed recipient, uint256 amount);
    event ExitCancelled(address indexed owner, uint256 amount);

    function testDepositAndRequestEvents() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        address recipient = address(0xB0B);
        vm.deal(alice, 3 ether);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit Deposited(alice, 3 ether);
        vm.prank(alice);
        ledger.deposit{value: 3 ether}();
        vm.expectEmit(true, true, false, true, address(ledger));
        emit ExitRequested(alice, recipient, 2 ether);
        vm.prank(alice);
        ledger.requestExit(payable(recipient), 2 ether);
        require(ledger.creditOf(alice) == 1 ether);
        (address to, uint256 amount) = ledger.pendingOf(alice);
        require(to == recipient && amount == 2 ether);
    }

    function testExecuteExit() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        address recipient = address(0xB0B);
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        ledger.deposit{value: 2 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(recipient), 1 ether);
        uint256 beforeBalance = recipient.balance;
        vm.expectEmit(true, true, false, true, address(ledger));
        emit ExitExecuted(alice, recipient, 1 ether);
        vm.prank(alice);
        ledger.executeExit(alice);
        require(recipient.balance == beforeBalance + 1 ether);
        require(ledger.creditOf(alice) == 1 ether);
        (address to, uint256 amount) = ledger.pendingOf(alice);
        require(to == address(0) && amount == 0);
    }

    function testCancelRestoresCreditAndAllowsNewRequest() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        vm.deal(alice, 2 ether);
        vm.prank(alice);
        ledger.deposit{value: 2 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(address(0xB0B)), 2 ether);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit ExitCancelled(alice, 2 ether);
        vm.prank(alice);
        ledger.cancelExit();
        require(ledger.creditOf(alice) == 2 ether);
        (address to, uint256 amount) = ledger.pendingOf(alice);
        require(to == address(0) && amount == 0);
        vm.prank(alice);
        ledger.requestExit(payable(alice), 1 ether);
        require(ledger.creditOf(alice) == 1 ether);
    }

    function testMultipleAccountsAreIndependent() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 3 ether);
        vm.deal(bob, 4 ether);
        vm.prank(alice);
        ledger.deposit{value: 3 ether}();
        vm.prank(bob);
        ledger.deposit{value: 4 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(alice), 2 ether);
        vm.prank(bob);
        ledger.requestExit(payable(bob), 1 ether);
        vm.prank(alice);
        ledger.cancelExit();
        require(ledger.creditOf(alice) == 3 ether);
        require(ledger.creditOf(bob) == 3 ether);
        (address to, uint256 amount) = ledger.pendingOf(bob);
        require(to == bob && amount == 1 ether);
        vm.prank(bob);
        ledger.executeExit(bob);
        require(ledger.creditOf(bob) == 3 ether);
    }

    function testZeroDepositAndInvalidRequests() external {
        WillowExitLedger ledger = new WillowExitLedger();
        vm.expectRevert(IContract.ZeroAmount.selector);
        ledger.deposit();
        vm.expectRevert(IContract.InvalidRecipient.selector);
        ledger.requestExit(payable(address(0)), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        ledger.requestExit(payable(address(0xB0B)), 0);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        ledger.requestExit(payable(address(0xB0B)), 1);
    }

    function testPendingAndMissingExitErrors() external {
        WillowExitLedger ledger = new WillowExitLedger();
        address alice = address(0xA11CE);
        vm.expectRevert(IContract.NoPendingExit.selector);
        vm.prank(alice);
        ledger.cancelExit();
        vm.expectRevert(IContract.NoPendingExit.selector);
        vm.prank(alice);
        ledger.executeExit(alice);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        ledger.deposit{value: 1 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(alice), 1 ether);
        vm.expectRevert(IContract.PendingExit.selector);
        vm.prank(alice);
        ledger.requestExit(payable(address(0)), 0);
    }

    function testTransferRejectionKeepsPendingExit() external {
        WillowExitLedger ledger = new WillowExitLedger();
        RejectingRecipient recipient = new RejectingRecipient();
        address alice = address(0xA11CE);
        vm.deal(alice, 1 ether);
        vm.prank(alice);
        ledger.deposit{value: 1 ether}();
        vm.prank(alice);
        ledger.requestExit(payable(address(recipient)), 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(alice);
        ledger.executeExit(alice);
        (address to, uint256 amount) = ledger.pendingOf(alice);
        require(to == address(recipient) && amount == 1 ether);
        require(ledger.creditOf(alice) == 0);
        vm.prank(alice);
        ledger.cancelExit();
        require(ledger.creditOf(alice) == 1 ether);
    }
}
