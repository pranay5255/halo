// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OsierVersionedCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract OsierCounterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event OperatorSet(address indexed account);
    event Upgraded(uint256 version);
    event Advanced(address indexed operator, uint256 amount, uint256 count);

    function testInitialStateAndOperatorEvent() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        require(c.admin() == address(this));
        require(c.operator() == address(0));
        require(c.version() == 1 && c.count() == 0);
        address worker = address(0x1234);
        vm.expectEmit(true, false, false, true, address(c));
        emit OperatorSet(worker);
        c.setOperator(worker);
        require(c.operator() == worker);
    }

    function testVersionOneAdvance() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        address worker = address(0x1234);
        c.setOperator(worker);
        vm.expectEmit(true, false, false, true, address(c));
        emit Advanced(worker, 7, 7);
        vm.prank(worker);
        c.advance(7);
        vm.prank(worker);
        c.advance(3);
        require(c.count() == 10);
    }

    function testUpgradePreservesStateAndChangesCounting() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        address worker = address(0x1234);
        c.setOperator(worker);
        vm.prank(worker);
        c.advance(5);
        vm.expectEmit(false, false, false, true, address(c));
        emit Upgraded(2);
        c.upgrade();
        require(c.version() == 2 && c.count() == 5 && c.operator() == worker);
        vm.expectEmit(true, false, false, true, address(c));
        emit Advanced(worker, 4, 13);
        vm.prank(worker);
        c.advance(4);
        require(c.count() == 13);
    }

    function testOperatorRotationAndDisable() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        address first = address(0x1234);
        address second = address(0x5678);
        c.setOperator(first);
        c.setOperator(second);
        vm.prank(first);
        vm.expectRevert(IContract.NotOperator.selector);
        c.advance(1);
        vm.prank(second);
        c.advance(2);
        c.setOperator(address(0));
        vm.prank(second);
        vm.expectRevert(IContract.NotOperator.selector);
        c.advance(1);
        require(c.count() == 2);
    }

    function testUnauthorizedRoleAssignment() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        vm.prank(address(0x1234));
        vm.expectRevert(IContract.NotAdmin.selector);
        c.setOperator(address(0x1234));
        require(c.operator() == address(0));
    }

    function testFinalVersionReverts() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        c.upgrade();
        vm.expectRevert(IContract.FinalVersion.selector);
        c.upgrade();
        require(c.version() == 2);
    }

    function testZeroAndRolePrecedence() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        address worker = address(0x1234);
        c.setOperator(worker);
        vm.prank(address(0x5678));
        vm.expectRevert(IContract.NotOperator.selector);
        c.advance(0);
        vm.prank(worker);
        vm.expectRevert(IContract.ZeroAmount.selector);
        c.advance(0);
        require(c.count() == 0);
    }

    function testCalculationOverflowRevertsWithoutChanges() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        c.setOperator(address(this));
        c.advance(type(uint256).max);
        vm.expectRevert(IContract.CalculationFailed.selector);
        c.advance(1);
        require(c.count() == type(uint256).max);
        c.upgrade();
        vm.expectRevert(IContract.CalculationFailed.selector);
        c.advance(type(uint256).max);
        require(c.count() == type(uint256).max && c.version() == 2);
    }
}
