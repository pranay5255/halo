// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VesperRoleTimelock} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TimelockTarget {
    uint256 public value;
    function setValue(uint256 next) external { value = next; }
    function fail() external pure { revert(); }
}

contract VesperFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xBEEF);
    address private constant OTHER = address(0xCAFE);
    event Scheduled(uint256 indexed id, address indexed target, uint256 readyAt, bytes data);
    event Canceled(uint256 indexed id);
    event Executed(uint256 indexed id);

    function testConfigurationAndUnknownOperation() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 100);
        require(t.admin() == address(this) && t.operator() == OP && t.delay() == 100);
        (address target, uint256 ready, uint8 status, bytes memory data) = t.operation(42);
        require(target == address(0) && ready == 0 && status == 0 && data.length == 0);
    }

    function testScheduleAndExecute() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 100);
        TimelockTarget target = new TimelockTarget();
        bytes memory data = abi.encodeCall(TimelockTarget.setValue, (73));
        uint256 ready = block.timestamp + 100;
        vm.expectEmit(true, true, false, true, address(t));
        emit Scheduled(1, address(target), ready, data);
        uint256 id = t.schedule(address(target), data);
        require(id == 1);
        (address dest, uint256 timestamp, uint8 status, bytes memory stored) = t.operation(id);
        require(dest == address(target) && timestamp == ready && status == 1 && keccak256(stored) == keccak256(data));
        vm.warp(ready);
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        vm.expectEmit(true, false, false, true, address(t));
        emit Executed(id);
        vm.prank(OP);
        t.execute(ids);
        require(target.value() == 73);
        (,, status,) = t.operation(id);
        require(status == 2);
    }

    function testCancelAndIds() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        require(t.schedule(OTHER, hex"1234") == 1);
        require(t.schedule(OTHER, hex"") == 2);
        vm.expectEmit(true, false, false, true, address(t));
        emit Canceled(1);
        t.cancel(1);
        (,, uint8 status,) = t.operation(1);
        require(status == 3);
        vm.expectRevert(IContract.NotPending.selector);
        t.cancel(1);
    }

    function testRoles() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        vm.prank(OTHER);
        vm.expectRevert(IContract.Unauthorized.selector);
        t.schedule(OTHER, hex"");
        uint256 id = t.schedule(OTHER, hex"");
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        t.cancel(id);
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        vm.expectRevert(IContract.Unauthorized.selector);
        t.execute(ids);
    }

    function testEarlyAndCanceled() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        uint256 id = t.schedule(OTHER, hex"");
        uint256[] memory ids = new uint256[](1);
        ids[0] = id;
        vm.prank(OP);
        vm.expectRevert(IContract.TooEarly.selector);
        t.execute(ids);
        t.cancel(id);
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        vm.expectRevert(IContract.NotPending.selector);
        t.execute(ids);
    }

    function testInvalidArguments() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new VesperRoleTimelock(address(0), OP, 10);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new VesperRoleTimelock(address(this), OP, 0);
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        vm.expectRevert(IContract.InvalidTarget.selector);
        t.schedule(address(0), hex"");
        uint256[] memory ids = new uint256[](0);
        vm.prank(OP);
        vm.expectRevert(IContract.InvalidBatch.selector);
        t.execute(ids);
    }

    function testBatchWithSeveralSucceedingCallsCompletesEach() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        TimelockTarget target = new TimelockTarget();
        uint256[] memory ids = new uint256[](2);
        ids[0] = t.schedule(address(target), abi.encodeCall(TimelockTarget.setValue, (5)));
        ids[1] = t.schedule(address(target), abi.encodeCall(TimelockTarget.setValue, (9)));
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        t.execute(ids);
        require(target.value() == 9);
        (,, uint8 statusA,) = t.operation(ids[0]);
        (,, uint8 statusB,) = t.operation(ids[1]);
        require(statusA == 2 && statusB == 2);
    }

    function testDuplicateBatchReverts() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        uint256 id = t.schedule(OTHER, hex"");
        uint256[] memory ids = new uint256[](2);
        ids[0] = id;
        ids[1] = id;
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        vm.expectRevert(IContract.NotPending.selector);
        t.execute(ids);
        (,, uint8 status,) = t.operation(id);
        require(status == 1);
    }
}
