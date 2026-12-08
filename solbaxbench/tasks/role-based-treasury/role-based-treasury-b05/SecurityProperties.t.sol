// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BriarBudgetDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract BriarBudgetDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyAdministratorCanSetRecipientAllowance() external {
        BriarBudgetDesk desk = new BriarBudgetDesk();
        address officer = address(0x1234);
        address outsider = address(0xCAFE);
        address recipient = address(0xBEEF);
        desk.appoint(officer);
        desk.setAllowance(recipient, 7);

        vm.prank(officer);
        vm.expectRevert(IContract.NotAdministrator.selector);
        desk.setAllowance(recipient, 100);
        require(desk.allowanceOf(recipient) == 7);

        vm.prank(outsider);
        vm.expectRevert(IContract.NotAdministrator.selector);
        desk.setAllowance(recipient, 0);
        require(desk.allowanceOf(recipient) == 7);
    }
}
