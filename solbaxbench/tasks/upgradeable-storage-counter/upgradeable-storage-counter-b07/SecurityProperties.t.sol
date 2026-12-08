// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SedgeVersionedConverter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract SedgeVersionedConverterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdministratorCanSelectVersion() external {
        SedgeVersionedConverter c = new SedgeVersionedConverter(address(0x100), address(0x200), address(0x300));
        address outsider = address(0xBAD);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        c.setVersion(2);
        require(c.version() == 1 && c.conversionCount() == 0);
        c.setVersion(2);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(outsider);
        c.setVersion(1);
        require(c.version() == 2 && c.admin() == address(this));
    }
}
