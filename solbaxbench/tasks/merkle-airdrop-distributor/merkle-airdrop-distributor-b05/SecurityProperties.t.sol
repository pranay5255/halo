// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SageMeridianDistributor} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract SageMeridianPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyCurrentOperatorCanChangePause() external {
        SageMeridianDistributor d = new SageMeridianDistributor(address(0x1234), bytes32(uint256(1)), 1);
        address first = address(0x1111);
        address second = address(0x2222);
        address outsider = address(0x3333);
        d.setOperator(first);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotOperator.selector);
        d.setPaused(true);
        require(!d.paused());
        vm.prank(first);
        d.setPaused(true);
        d.setOperator(second);
        vm.prank(first);
        vm.expectRevert(IContract.NotOperator.selector);
        d.setPaused(false);
        require(d.paused());
        vm.prank(second);
        d.setPaused(false);
        require(!d.paused());
    }
}
