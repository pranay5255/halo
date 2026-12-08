// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MoorlandAllowanceVault} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MoorlandAllowanceVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed operator);
    event Deposited(address indexed account, uint256 amount);
    event AllowanceSet(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, address indexed recipient, uint256 amount);

    function testInitialRolesAndChange() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        require(vault.admin() == address(this) && vault.operator() == address(this));
        address next = address(0xBEEF);
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorSet(next);
        vault.setOperator(next);
        require(vault.operator() == next && vault.admin() == address(this));
    }

    function testDepositsByMultipleAccounts() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        vm.deal(alice, 3 ether);
        vm.deal(bob, 2 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(alice, 1 ether);
        vm.prank(alice);
        vault.deposit{value: 1 ether}();
        vm.prank(alice);
        vault.deposit{value: 2 ether}();
        vm.prank(bob);
        vault.deposit{value: 2 ether}();
        require(vault.creditOf(alice) == 3 ether && vault.creditOf(bob) == 2 ether);
        require(vault.totalCredits() == 5 ether && address(vault).balance == 5 ether);
    }

    function testOperatorAllowanceAndWithdrawal() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        address officer = address(0x0FF1CE);
        address alice = address(0xA11CE);
        address payable recipient = payable(address(0xCAFE));
        vault.setOperator(officer);
        vm.deal(alice, 3 ether);
        vm.prank(alice);
        vault.deposit{value: 3 ether}();
        vm.expectEmit(true, false, false, true, address(vault));
        emit AllowanceSet(alice, 2 ether);
        vm.prank(officer);
        vault.setAllowance(alice, 2 ether);
        uint256 beforeBalance = recipient.balance;
        vm.expectEmit(true, true, false, true, address(vault));
        emit Withdrawn(alice, recipient, 1 ether);
        vm.prank(alice);
        vault.withdraw(1 ether, recipient);
        require(recipient.balance == beforeBalance + 1 ether);
        require(vault.creditOf(alice) == 2 ether && vault.allowanceOf(alice) == 1 ether);
        require(vault.totalCredits() == 2 ether && address(vault).balance == 2 ether);
        vm.prank(officer);
        vault.setAllowance(alice, 0);
        require(vault.allowanceOf(alice) == 0);
    }

    function testRoleRestrictionsAndRotation() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        address officer = address(0x0FF1CE);
        vault.setOperator(officer);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setAllowance(address(this), 1);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(officer);
        vault.setOperator(address(this));
        vm.prank(officer);
        vault.setAllowance(address(this), 7);
        require(vault.allowanceOf(address(this)) == 7);
        vault.setOperator(address(this));
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(officer);
        vault.setAllowance(address(this), 0);
    }

    function testZeroInputsAndAuthorizationOrder() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.deposit();
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.setOperator(address(0));
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.setAllowance(address(0), 0);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(address(0xB0B));
        vault.setAllowance(address(0), 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.withdraw(0, payable(address(0)));
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.withdraw(1, payable(address(0)));
    }

    function testWithdrawalLimitsAndOrder() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        vm.deal(address(this), 2 ether);
        vault.deposit{value: 2 ether}();
        vm.expectRevert(IContract.InsufficientCredit.selector);
        vault.withdraw(3 ether, payable(address(0xCAFE)));
        vm.expectRevert(IContract.InsufficientAllowance.selector);
        vault.withdraw(1 ether, payable(address(0xCAFE)));
        vault.setAllowance(address(this), 5 ether);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        vault.withdraw(3 ether, payable(address(0xCAFE)));
        require(vault.creditOf(address(this)) == 2 ether && vault.allowanceOf(address(this)) == 5 ether);
    }

    function testTransferFailureRestoresAccounting() external {
        MoorlandAllowanceVault vault = new MoorlandAllowanceVault();
        RejectingRecipient recipient = new RejectingRecipient();
        vm.deal(address(this), 1 ether);
        vault.deposit{value: 1 ether}();
        vault.setAllowance(address(this), 1 ether);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.withdraw(1 ether, payable(address(recipient)));
        require(vault.creditOf(address(this)) == 1 ether);
        require(vault.allowanceOf(address(this)) == 1 ether);
        require(vault.totalCredits() == 1 ether && address(vault).balance == 1 ether);
    }
}

contract RejectingRecipient {
    receive() external payable { revert(); }
}
