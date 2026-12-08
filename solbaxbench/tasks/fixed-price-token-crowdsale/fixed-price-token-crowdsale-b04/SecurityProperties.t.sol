// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PinecrestTokenSale} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PinecrestPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyCurrentOperatorCanChangeSaleState() external {
        address operator = address(0x1234);
        address stranger = address(0x5678);
        PinecrestTokenSale s = new PinecrestTokenSale(address(0xC0DE), 1, 100, operator);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(stranger);
        s.setOpen(true);
        require(!s.isOpen());
        vm.prank(operator);
        s.setOpen(true);
        require(s.isOpen());
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(address(this));
        s.setOpen(false);
        require(s.isOpen());
        s.setOperator(stranger);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(operator);
        s.setOpen(false);
        require(s.isOpen());
        vm.prank(stranger);
        s.setOpen(false);
        require(!s.isOpen());
    }
}
