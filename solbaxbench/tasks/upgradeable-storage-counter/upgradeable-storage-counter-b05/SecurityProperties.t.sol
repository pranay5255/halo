// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OsierVersionedCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract OsierCounterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanSelectNextImplementation() external {
        OsierVersionedCounter c = new OsierVersionedCounter();
        address worker = address(0x1234);
        address outsider = address(0x5678);
        c.setOperator(worker);
        vm.prank(worker);
        c.advance(9);
        vm.prank(worker);
        vm.expectRevert(IContract.NotAdmin.selector);
        c.upgrade();
        require(c.version() == 1 && c.count() == 9 && c.operator() == worker);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdmin.selector);
        c.upgrade();
        require(c.version() == 1 && c.count() == 9);
        c.upgrade();
        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdmin.selector);
        c.upgrade();
        require(c.version() == 2 && c.count() == 9);
    }
}
