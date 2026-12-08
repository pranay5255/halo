// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VesperPolicyTimelock} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VesperPolicyTimelockFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Requested(uint256 value, uint256 readyAt);
    event Cancelled(uint256 value);
    event Executed(uint256 value);

    function testInitialState() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        require(t.governor() == address(this));
        require(t.delay() == 1 days);
        require(t.setting() == 0);
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(!exists && value == 0 && readyAt == 0);
    }

    function testRequestRecordsAndEmits() external {
        vm.warp(1000);
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        vm.expectEmit(false, false, false, true, address(t));
        emit Requested(42, 1000 + 1 days);
        t.request(42);
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(exists && value == 42 && readyAt == 1000 + 1 days);
        require(t.setting() == 0);
    }

    function testAnyoneCanExecuteAtBoundary() external {
        vm.warp(1000);
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(42);
        vm.warp(1000 + 1 days);
        vm.expectEmit(false, false, false, true, address(t));
        emit Executed(42);
        vm.prank(address(0xBEEF));
        t.execute();
        require(t.setting() == 42);
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(!exists && value == 0 && readyAt == 0);
    }

    function testCancelClearsAndAllowsNewRequest() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(9);
        vm.expectEmit(false, false, false, true, address(t));
        emit Cancelled(9);
        t.cancel();
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(!exists && value == 0 && readyAt == 0);
        require(t.setting() == 0);
        t.request(11);
        (exists, value, readyAt) = t.pending();
        require(exists && value == 11 && readyAt == block.timestamp + 1 days);
    }

    function testZeroValueCanBeRequestedAndExecuted() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(7);
        vm.warp(block.timestamp + 1 days);
        t.execute();
        t.request(0);
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(exists && value == 0);
        vm.warp(readyAt);
        t.execute();
        require(t.setting() == 0);
        (exists, value, readyAt) = t.pending();
        require(!exists && value == 0 && readyAt == 0);
    }

    function testDuplicateRequestReverts() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(3);
        vm.expectRevert(IContract.AlreadyPending.selector);
        t.request(4);
        (bool exists, uint256 value,) = t.pending();
        require(exists && value == 3);
    }

    function testEarlyExecutionReverts() external {
        vm.warp(1000);
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(5);
        vm.warp(1000 + 1 days - 1);
        vm.expectRevert(IContract.TooEarly.selector);
        t.execute();
        require(t.setting() == 0);
        (bool exists, uint256 value,) = t.pending();
        require(exists && value == 5);
    }

    function testMissingRequestReverts() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        vm.expectRevert(IContract.NoPending.selector);
        t.cancel();
        vm.expectRevert(IContract.NoPending.selector);
        t.execute();
    }

    function testOtherActorCannotCancel() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        t.request(12);
        vm.prank(address(0xCAFE));
        vm.expectRevert(IContract.NotGovernor.selector);
        t.cancel();
        (bool exists, uint256 value,) = t.pending();
        require(exists && value == 12);
    }
}
