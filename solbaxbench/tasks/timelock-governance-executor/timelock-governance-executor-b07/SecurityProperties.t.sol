// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThornwoodConversionClock} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract ThornwoodConversionClockPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdministratorCanScheduleInventoryConversion() external {
        ThornwoodConversionClock clock = new ThornwoodConversionClock(address(0x1111), address(0x2222), address(0x3333), address(0x4444), 100);
        address outsider = address(0xBEEF);
        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdmin.selector);
        clock.schedule(100, outsider);
        (uint256 amount, address recipient, uint256 readyAt) = clock.pending();
        require(amount == 0 && recipient == address(0) && readyAt == 0);
        clock.schedule(50, address(0x5555));
        (amount, recipient, readyAt) = clock.pending();
        require(amount == 50 && recipient == address(0x5555) && readyAt == block.timestamp + 100);
    }
}
