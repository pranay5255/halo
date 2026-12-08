// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VesperPolicyTimelock} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function warp(uint256 timestamp) external;
}

contract VesperPolicyTimelockPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyGovernorCanCreateRequest() external {
        VesperPolicyTimelock t = new VesperPolicyTimelock();
        address outsider = address(0xBEEF);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotGovernor.selector);
        t.request(77);
        (bool exists, uint256 value, uint256 readyAt) = t.pending();
        require(!exists && value == 0 && readyAt == 0);
        vm.warp(block.timestamp + 1 days);
        vm.expectRevert(IContract.NoPending.selector);
        t.execute();
        require(t.setting() == 0);
    }
}
