// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {BeaconWithdrawalDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract BeaconWithdrawalDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyOperatorMayProcessPendingWithdrawal() external {
        BeaconWithdrawalDesk desk = new BeaconWithdrawalDesk();
        address depositor = address(0xA11CE);
        address officer = address(0x0FF1);
        address outsider = address(0xBAD);
        vm.deal(depositor, 2 ether);
        vm.prank(depositor);
        desk.deposit{value: 2 ether}();
        vm.prank(depositor);
        desk.requestWithdrawal(1 ether);
        desk.appointOperator(officer);

        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(outsider);
        desk.processWithdrawal(payable(depositor));
        require(desk.pending(depositor) == 1 ether);
        require(desk.available(depositor) == 1 ether);
        require(address(desk).balance == 2 ether);

        vm.expectRevert(IContract.NotOperator.selector);
        desk.processWithdrawal(payable(depositor));
        require(desk.pending(depositor) == 1 ether);
        vm.prank(officer);
        desk.processWithdrawal(payable(depositor));
        require(desk.pending(depositor) == 0);
    }
}
