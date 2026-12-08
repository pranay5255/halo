// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GarnetDelayExecutor} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract GarnetTarget {
    uint256 public value;
    function setValue(uint256 next) external { value = next; }
    function fail() external pure { revert(); }
}

contract GarnetFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OPERATOR = address(0x1234);
    event Scheduled(bytes32 indexed id, address indexed target, uint256 timestamp);
    event Executed(bytes32 indexed id, address indexed target);
    event Cancelled(bytes32 indexed id);
    event OperatorChanged(address indexed account);

    function testSettingsAndOperatorChange() external {
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 100);
        require(executor.admin() == address(this));
        require(executor.operator() == OPERATOR);
        require(executor.delay() == 100);
        address next = address(0x5678);
        vm.expectEmit(true, false, false, true, address(executor));
        emit OperatorChanged(next);
        executor.setOperator(next);
        require(executor.operator() == next);
    }

    function testScheduleAndExecuteAtBoundary() external {
        vm.warp(1000);
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 100);
        GarnetTarget target = new GarnetTarget();
        bytes memory data = abi.encodeCall(GarnetTarget.setValue, (42));
        bytes32 salt = bytes32(uint256(7));
        bytes32 id = executor.operationId(address(target), data, salt);
        require(id == keccak256(abi.encode(address(target), data, salt)));
        vm.expectEmit(true, true, false, true, address(executor));
        emit Scheduled(id, address(target), 1100);
        executor.schedule(address(target), data, salt);
        require(executor.readyAt(id) == 1100);
        vm.warp(1100);
        vm.expectEmit(true, true, false, true, address(executor));
        emit Executed(id, address(target));
        vm.prank(OPERATOR);
        executor.execute(address(target), data, salt);
        require(target.value() == 42);
        require(executor.readyAt(id) == 0);
        executor.schedule(address(target), data, salt);
        require(executor.readyAt(id) == 1200);
    }

    function testCancelAndReschedule() external {
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 10);
        bytes memory data = hex"1234";
        bytes32 salt = bytes32(uint256(1));
        address target = address(0x8888);
        bytes32 id = executor.operationId(target, data, salt);
        executor.schedule(target, data, salt);
        vm.expectEmit(true, false, false, true, address(executor));
        emit Cancelled(id);
        executor.cancel(id);
        require(executor.readyAt(id) == 0);
        executor.schedule(target, data, salt);
        require(executor.readyAt(id) != 0);
    }

    function testTooEarlyAndMissing() external {
        vm.warp(1000);
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 20);
        address target = address(0x8888);
        bytes memory data = hex"abcd";
        bytes32 salt = bytes32(uint256(2));
        vm.expectRevert(IContract.NotScheduled.selector);
        vm.prank(OPERATOR);
        executor.execute(target, data, salt);
        executor.schedule(target, data, salt);
        vm.warp(1019);
        vm.expectRevert(IContract.TooEarly.selector);
        vm.prank(OPERATOR);
        executor.execute(target, data, salt);
        require(executor.readyAt(executor.operationId(target, data, salt)) == 1020);
    }

    function testDuplicateAndInvalidInputs() external {
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 10);
        vm.expectRevert(IContract.ZeroAddress.selector);
        executor.setOperator(address(0));
        vm.expectRevert(IContract.ZeroAddress.selector);
        executor.schedule(address(0), "", bytes32(0));
        executor.schedule(address(0x8888), "", bytes32(0));
        vm.expectRevert(IContract.AlreadyScheduled.selector);
        executor.schedule(address(0x8888), "", bytes32(0));
        vm.expectRevert(IContract.NotScheduled.selector);
        executor.cancel(bytes32(uint256(999)));
    }

    function testUnsuccessfulCallRemainsPending() external {
        vm.warp(1000);
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 10);
        GarnetTarget target = new GarnetTarget();
        bytes memory data = abi.encodeCall(GarnetTarget.fail, ());
        bytes32 id = executor.operationId(address(target), data, bytes32(0));
        executor.schedule(address(target), data, bytes32(0));
        vm.warp(1010);
        vm.expectRevert(IContract.CallFailed.selector);
        vm.prank(OPERATOR);
        executor.execute(address(target), data, bytes32(0));
        require(executor.readyAt(id) == 1010);
    }

    function testRoleChangesAffectExecution() external {
        vm.warp(1000);
        GarnetDelayExecutor executor = new GarnetDelayExecutor(OPERATOR, 10);
        address next = address(0x5678);
        executor.schedule(address(0x8888), "", bytes32(0));
        executor.setOperator(next);
        vm.warp(1010);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(OPERATOR);
        executor.execute(address(0x8888), "", bytes32(0));
        vm.prank(next);
        executor.execute(address(0x8888), "", bytes32(0));
    }

    function testConstructorValidation() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new GarnetDelayExecutor(address(0), 10);
        vm.expectRevert(IContract.ZeroDelay.selector);
        new GarnetDelayExecutor(OPERATOR, 0);
    }
}
