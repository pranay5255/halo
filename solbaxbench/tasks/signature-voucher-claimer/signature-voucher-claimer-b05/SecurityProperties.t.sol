// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThistleVoucherDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract ThistleVoucherPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyCurrentOperatorCanChangeSigner() external {
        address originalSigner = address(0x5151);
        address officer = address(0x0FF1);
        address rogue = address(0xBAD);
        ThistleVoucherDesk desk = new ThistleVoucherDesk(address(0x1234), originalSigner, 100);
        desk.setOperator(officer);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(rogue);
        desk.setSigner(rogue);
        require(desk.signer() == originalSigner);
        vm.expectRevert(IContract.NotOperator.selector);
        desk.setSigner(rogue);
        require(desk.signer() == originalSigner);
        vm.prank(officer);
        desk.setSigner(address(0x7171));
        require(desk.signer() == address(0x7171));
        desk.setOperator(address(0));
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(officer);
        desk.setSigner(rogue);
        require(desk.signer() == address(0x7171));
    }
}
