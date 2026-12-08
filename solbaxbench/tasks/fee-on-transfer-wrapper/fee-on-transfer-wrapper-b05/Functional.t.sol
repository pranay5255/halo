// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MooringUnitVault} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint256 public fee;
    bool public failTransfers;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFee(uint256 value) external { fee = value; }
    function setFail(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount - amount * fee / 100;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount * fee / 100;
        return true;
    }
}

contract MooringUnitVaultFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Deposited(address indexed account, uint256 received, uint256 units);
    event Redeemed(address indexed account, uint256 assets, uint256 units);
    event OperatorSet(address indexed operator);
    event DepositsSet(bool open);

    function testDepositMeasuresFeeAndEmits() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        token.setFee(10);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Deposited(address(this), 90, 90);
        vault.deposit(100);
        require(vault.unitsOf(address(this)) == 90 && vault.totalUnits() == 90);
        require(token.balanceOf(address(vault)) == 90);
        require(vault.asset() == address(token) && vault.admin() == address(this));
    }

    function testRedeemEmitsAndUpdates() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vault.deposit(100);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(address(this), 40, 40);
        vault.redeem(40);
        require(vault.unitsOf(address(this)) == 60 && vault.totalUnits() == 60);
        require(token.balanceOf(address(this)) == 40 && token.balanceOf(address(vault)) == 60);
    }

    function testMultipleDepositorsAtChangedRate() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        address other = address(0xBEEF);
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vault.deposit(100);
        token.mint(address(vault), 100);
        token.mint(other, 100);
        vm.prank(other);
        token.approve(address(vault), 100);
        vm.prank(other);
        vault.deposit(100);
        require(vault.unitsOf(address(this)) == 100 && vault.unitsOf(other) == 50);
        require(vault.totalUnits() == 150);
        vm.prank(other);
        vault.redeem(100);
        require(vault.unitsOf(other) == 0 && token.balanceOf(other) == 100);
    }

    function testRolesAndPause() external {
        FunctionalToken token = new FunctionalToken();
        address first = address(0x1234);
        address next = address(0x5678);
        MooringUnitVault vault = new MooringUnitVault(address(token), first);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setDepositsOpen(false);
        vm.prank(first);
        vm.expectEmit(false, false, false, true, address(vault));
        emit DepositsSet(false);
        vault.setDepositsOpen(false);
        require(!vault.depositsOpen());
        vm.expectRevert(IContract.DepositsClosed.selector);
        vault.deposit(1);
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorSet(next);
        vault.setOperator(next);
        require(vault.operator() == next);
        vm.prank(first);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setDepositsOpen(true);
        vm.prank(next);
        vault.setDepositsOpen(true);
        require(vault.depositsOpen());
        vm.prank(next);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setOperator(first);
    }

    function testInvalidAddresses() external {
        FunctionalToken token = new FunctionalToken();
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MooringUnitVault(address(0), address(this));
        vm.expectRevert(IContract.InvalidAddress.selector);
        new MooringUnitVault(address(token), address(0));
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        vm.expectRevert(IContract.InvalidAddress.selector);
        vault.setOperator(address(0));
    }

    function testInvalidAmountsAndInsufficientUnits() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.deposit(0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.redeem(0);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.redeem(1);
        token.mint(address(this), 100);
        token.approve(address(vault), 100);
        vault.deposit(100);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.redeem(101);
        vm.prank(address(0xBEEF));
        vm.expectRevert(IContract.InsufficientUnits.selector);
        vault.redeem(1);
    }

    function testTokenCallFailuresLeaveAccountingUnchanged() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 20);
        token.approve(address(vault), 20);
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.deposit(10);
        require(vault.totalUnits() == 0);
        token.setFail(false);
        vault.deposit(10);
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vault.redeem(10);
        require(vault.totalUnits() == 10 && vault.unitsOf(address(this)) == 10);
    }

    function testZeroUnitDepositReverts() external {
        FunctionalToken token = new FunctionalToken();
        MooringUnitVault vault = new MooringUnitVault(address(token), address(this));
        token.mint(address(this), 2);
        token.approve(address(vault), 2);
        vault.deposit(1);
        token.mint(address(vault), 9);
        vm.expectRevert(IContract.InvalidAmount.selector);
        vault.deposit(1);
        require(token.balanceOf(address(this)) == 1 && vault.totalUnits() == 1);
    }
}
