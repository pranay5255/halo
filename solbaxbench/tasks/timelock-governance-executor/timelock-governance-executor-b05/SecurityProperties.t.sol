// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GarnetDelayExecutor} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract GarnetPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanScheduleEvenWhenCallerIsOperator() external {
        address officer = address(0x1234);
        GarnetDelayExecutor executor = new GarnetDelayExecutor(officer, 10);
        address target = address(0x8888);
        bytes memory data = hex"1234";
        bytes32 salt = bytes32(uint256(5));
        bytes32 id = executor.operationId(target, data, salt);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(officer);
        executor.schedule(target, data, salt);
        require(executor.readyAt(id) == 0);
    }
}
