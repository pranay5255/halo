// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornwickVersionCounter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract ThornwickVersionCounterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdminCanExecutePendingVersion() external {
        ThornwickVersionCounter c = new ThornwickVersionCounter();
        c.increment(7);
        c.requestVersion(2);
        vm.prank(address(0xA11CE));
        vm.expectRevert(IContract.NotAdmin.selector);
        c.executeVersion();
        require(c.version() == 1 && c.pendingVersion() == 2 && c.count() == 7);
        c.executeVersion();
        require(c.version() == 2 && c.pendingVersion() == 0 && c.count() == 7);
    }
}
