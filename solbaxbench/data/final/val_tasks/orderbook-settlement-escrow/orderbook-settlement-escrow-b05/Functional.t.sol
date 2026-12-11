// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RillOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PlainToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract RillOrderEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant OP = address(0xC0FFEE);
    event Deposited(address indexed account, uint256 requested, uint256 credited);
    event OrderOpened(uint256 indexed id, address indexed maker, address indexed beneficiary, uint256 amount);
    event Filled(uint256 indexed id, address indexed beneficiary, uint256 amount);
    event OperatorSet(address indexed operator);

    function testDepositAndViews() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        t.mint(ALICE, 100);
        vm.expectEmit(true, false, false, true, address(e));
        emit Deposited(ALICE, 80, 80);
        vm.prank(ALICE);
        e.deposit(80);
        require(e.token() == address(t) && e.admin() == address(this) && e.operator() == OP);
        require(e.balance(ALICE) == 80 && t.balanceOf(address(e)) == 80);
    }

    function testPartialFillsAndWithdraw() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        t.mint(ALICE, 100);
        vm.prank(ALICE); e.deposit(100);
        vm.expectEmit(true, true, true, true, address(e));
        emit OrderOpened(1, ALICE, BOB, 90);
        vm.prank(ALICE); uint256 id = e.openOrder(BOB, 90);
        vm.expectEmit(true, true, false, true, address(e));
        emit Filled(id, BOB, 30);
        vm.prank(OP); e.fill(id, 30);
        vm.prank(OP); e.fill(id, 20);
        (address maker, address beneficiary, uint256 remaining) = e.order(id);
        require(maker == ALICE && beneficiary == BOB && remaining == 40);
        require(e.balance(ALICE) == 10 && e.balance(BOB) == 50);
        vm.prank(BOB); e.withdraw(50);
        require(e.balance(BOB) == 0 && t.balanceOf(BOB) == 50);
    }

    function testCancelAndSequentialOrders() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        t.mint(ALICE, 100);
        vm.prank(ALICE); e.deposit(100);
        vm.prank(ALICE); uint256 first = e.openOrder(BOB, 70);
        vm.prank(OP); e.fill(first, 20);
        vm.prank(ALICE); e.cancel(first);
        require(e.balance(ALICE) == 80 && e.balance(BOB) == 20);
        (, , uint256 remaining) = e.order(first);
        require(remaining == 0);
        vm.prank(ALICE); uint256 second = e.openOrder(BOB, 10);
        require(first == 1 && second == 2);
    }

    function testRoleSeparationAndRotation() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP); e.setOperator(BOB);
        vm.expectEmit(true, false, false, true, address(e));
        emit OperatorSet(BOB);
        e.setOperator(BOB);
        require(e.operator() == BOB);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP); e.fill(1, 1);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(BOB); e.fill(1, 1);
        vm.expectRevert(IContract.ZeroAddress.selector);
        e.setOperator(address(0));
    }

    function testAmountAndBalanceErrors() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        vm.expectRevert(IContract.ZeroAmount.selector); e.deposit(0);
        vm.expectRevert(IContract.ZeroAmount.selector); e.withdraw(0);
        vm.expectRevert(IContract.InsufficientBalance.selector); e.withdraw(1);
        vm.expectRevert(IContract.ZeroAddress.selector); e.openOrder(address(0), 1);
        vm.expectRevert(IContract.ZeroAmount.selector); e.openOrder(BOB, 0);
        vm.expectRevert(IContract.InsufficientBalance.selector); e.openOrder(BOB, 1);
    }

    function testOrderErrorsAndCompletion() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        t.mint(ALICE, 20);
        vm.prank(ALICE); e.deposit(20);
        vm.prank(ALICE); uint256 id = e.openOrder(BOB, 20);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(BOB); e.cancel(id);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OP); e.fill(id, 0);
        vm.expectRevert(IContract.ExcessFill.selector);
        vm.prank(OP); e.fill(id, 21);
        vm.prank(OP); e.fill(id, 20);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(ALICE); e.cancel(id);
        vm.expectRevert(IContract.InvalidOrder.selector);
        vm.prank(OP); e.fill(id, 1);
        require(e.balance(BOB) == 20);
    }

    function testTransferFailuresPreserveCredits() external {
        PlainToken t = new PlainToken();
        RillOrderEscrow e = new RillOrderEscrow(address(t), OP);
        t.mint(ALICE, 50);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE); e.deposit(50);
        t.setFail(false);
        vm.prank(ALICE); e.deposit(50);
        t.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE); e.withdraw(20);
        require(e.balance(ALICE) == 50 && t.balanceOf(address(e)) == 50);
    }
}
