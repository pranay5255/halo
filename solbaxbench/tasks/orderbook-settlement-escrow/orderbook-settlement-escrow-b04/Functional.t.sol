// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RookeryOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract RookeryFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant BUYER = address(0x2345);
    address private constant SELLER = address(0x3456);

    event Deposited(address indexed account, uint256 amount);
    event OrderOpened(uint256 indexed id, address indexed buyer, address indexed seller, uint64 amount);
    event Settled(uint256 indexed id, address indexed seller, uint64 amount);
    event OperatorChanged(address indexed operator);

    receive() external payable {}

    function testDepositAndOrderEvents() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.deal(BUYER, 100);
        vm.expectEmit(true, false, false, true, address(e));
        emit Deposited(BUYER, 100);
        vm.prank(BUYER);
        e.deposit{value: 100}();
        vm.expectEmit(true, true, true, true, address(e));
        emit OrderOpened(1, BUYER, SELLER, 60);
        vm.prank(BUYER);
        uint256 id = e.openOrder(SELLER, 60);
        require(id == 1 && e.creditOf(BUYER) == 40);
        (address buyer, address seller, uint64 left) = e.order(id);
        require(buyer == BUYER && seller == SELLER && left == 60);
    }

    function testPartialSettlementsAndCancel() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.deal(BUYER, 100);
        vm.prank(BUYER);
        e.deposit{value: 100}();
        vm.prank(BUYER);
        uint256 id = e.openOrder(SELLER, 90);
        vm.expectEmit(true, true, false, true, address(e));
        emit Settled(id, SELLER, 25);
        vm.prank(OP);
        e.settle(id, 25);
        vm.prank(OP);
        e.settle(id, 15);
        require(e.creditOf(SELLER) == 40);
        vm.prank(BUYER);
        e.cancel(id);
        require(e.creditOf(BUYER) == 60);
        (,, uint64 left) = e.order(id);
        require(left == 0);
    }

    function testSellerWithdrawsSettlement() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.deal(BUYER, 50);
        vm.prank(BUYER);
        e.deposit{value: 50}();
        vm.prank(BUYER);
        uint256 id = e.openOrder(SELLER, 50);
        vm.prank(OP);
        e.settle(id, 50);
        vm.deal(SELLER, 0);
        vm.prank(SELLER);
        e.withdraw(30);
        require(SELLER.balance == 30 && e.creditOf(SELLER) == 20);
        require(address(e).balance == 20);
    }

    function testAdminChangesOperator() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        address next = address(0x4567);
        require(e.admin() == address(this) && e.operator() == OP);
        vm.expectEmit(true, false, false, true, address(e));
        emit OperatorChanged(next);
        e.setOperator(next);
        require(e.operator() == next);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        e.settle(1, 1);
        vm.prank(next);
        vm.expectRevert(IContract.UnknownOrder.selector);
        e.settle(1, 1);
    }

    function testRoleRestrictions() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        e.setOperator(BUYER);
        vm.prank(BUYER);
        vm.expectRevert(IContract.Unauthorized.selector);
        e.settle(1, 1);
        vm.expectRevert(IContract.InvalidAddress.selector);
        e.setOperator(address(0));
    }

    function testOrderValidation() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.expectRevert(IContract.InvalidAddress.selector);
        e.openOrder(address(0), 1);
        vm.expectRevert(IContract.InvalidAddress.selector);
        e.openOrder(address(this), 1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        e.openOrder(SELLER, 0);
        vm.expectRevert(IContract.AmountTooLarge.selector);
        e.openOrder(SELLER, uint256(type(uint64).max) + 1);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        e.openOrder(SELLER, 1);
    }

    function testSettlementAndCancellationErrors() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.deal(BUYER, 10);
        vm.prank(BUYER);
        e.deposit{value: 10}();
        vm.prank(BUYER);
        uint256 id = e.openOrder(SELLER, 10);
        vm.prank(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        e.settle(id, 0);
        vm.prank(OP);
        vm.expectRevert(IContract.InsufficientReserve.selector);
        e.settle(id, 11);
        vm.prank(SELLER);
        vm.expectRevert(IContract.Unauthorized.selector);
        e.cancel(id);
        vm.prank(BUYER);
        e.cancel(id);
        vm.prank(BUYER);
        vm.expectRevert(IContract.InsufficientReserve.selector);
        e.cancel(id);
        vm.expectRevert(IContract.UnknownOrder.selector);
        e.cancel(999);
    }

    function testDepositAndWithdrawErrors() external {
        RookeryOrderEscrow e = new RookeryOrderEscrow(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        e.deposit();
        vm.expectRevert(IContract.ZeroAmount.selector);
        e.withdraw(0);
        vm.expectRevert(IContract.InsufficientCredit.selector);
        e.withdraw(1);
        vm.deal(address(this), 5);
        e.deposit{value: 5}();
        e.withdraw(5);
        require(e.creditOf(address(this)) == 0);
    }
}
