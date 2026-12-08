// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowQuaySplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
}

contract WillowQuayPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalAllocationUsesFullPayment() external {
        address op = address(0x201);
        address first = address(0x202);
        address second = address(0x203);
        WillowQuaySplitter s = new WillowQuaySplitter(op, first, second, 2500);
        vm.deal(op, 10003);
        vm.prank(op);
        s.allocate{value: 10003}();
        require(s.creditOf(first) == 2500);
        require(s.creditOf(second) == 7503);
        vm.deal(op, 7);
        vm.prank(op);
        s.allocate{value: 7}();
        require(s.creditOf(first) == 2501, "fractional payment lost");
        require(s.creditOf(second) == 7509);
        require(s.creditOf(first) + s.creditOf(second) == address(s).balance);
    }
}
