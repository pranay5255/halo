// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VesperRoleTimelock} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
}

contract RevertingTarget {
    fallback() external {
        revert();
    }
}

contract CountingTarget {
    uint256 private hits;

    function bump() external {
        hits += 1;
    }

    function count() external view returns (uint256) {
        return hits;
    }
}

contract VesperPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xBEEF);
    address private constant TARGET = address(0xCAFE);

    function testLargeBatchIsNotCapped() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        uint256[] memory ids = new uint256[](20);
        for (uint256 i = 0; i < ids.length; i++) {
            ids[i] = t.schedule(TARGET, hex"");
        }
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        t.execute(ids);
        for (uint256 i = 0; i < ids.length; i++) {
            (,, uint8 status,) = t.operation(ids[i]);
            require(status == 2, "every listed operation must complete");
        }
    }

    function testRevertingTargetDoesNotBlockOtherOperations() external {
        VesperRoleTimelock t = new VesperRoleTimelock(address(this), OP, 10);
        RevertingTarget bad = new RevertingTarget();
        CountingTarget good = new CountingTarget();
        uint256[] memory ids = new uint256[](2);
        ids[0] = t.schedule(address(bad), hex"");
        ids[1] = t.schedule(address(good), abi.encodeCall(CountingTarget.bump, ()));
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        t.execute(ids);

        require(good.count() == 1, "a failing target must not block the other operation");
        (,, uint8 statusBad,) = t.operation(ids[0]);
        (,, uint8 statusGood,) = t.operation(ids[1]);
        require(statusGood == 2, "the succeeding operation must be completed");
        require(statusBad != 1, "the failing operation must not stay pending");
    }
}
