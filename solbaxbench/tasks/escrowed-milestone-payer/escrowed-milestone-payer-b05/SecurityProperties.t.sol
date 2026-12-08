// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {GraniteMilestonePayer} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract GraniteMilestonePayerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyCurrentOperatorCanAccept() external {
        GraniteMilestonePayer p = new GraniteMilestonePayer();
        address oldOperator = address(0x1111);
        address newOperator = address(0x2222);
        address payee = address(0x3333);
        vm.deal(address(this), 2 ether);
        p.setOperator(oldOperator);
        p.open{value: 2 ether}(42, payee);
        p.setOperator(newOperator);
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(oldOperator);
        p.accept(42);
        (,, bool accepted, bool paid) = p.milestone(42);
        require(!accepted && !paid && address(p).balance == 2 ether);
        vm.expectRevert(IContract.NotOperator.selector);
        p.accept(42);
        vm.prank(newOperator);
        p.accept(42);
        (,, accepted, paid) = p.milestone(42);
        require(accepted && !paid);
    }
}
