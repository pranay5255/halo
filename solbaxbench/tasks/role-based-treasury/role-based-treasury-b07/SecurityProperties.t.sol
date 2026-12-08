// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MistralConversionTreasury} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract MistralConversionPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdministratorCanChangeOfficer() external {
        MistralConversionTreasury treasury = new MistralConversionTreasury(address(0x101), address(0x102), address(0x103));
        address officer = address(0xA11CE);
        address rogue = address(0xB0B);
        treasury.setOfficer(officer);
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(rogue);
        treasury.setOfficer(rogue);
        require(treasury.officer() == officer, "officer changed");
    }
}
