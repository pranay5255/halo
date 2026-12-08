// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowbrookYieldDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract WillowbrookPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xABC);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function testFractionalTakeBurnsCeiling() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(ALICE, 10);
        vm.prank(ALICE);
        desk.stake{value: 10}();
        vm.deal(OP, 5);
        vm.prank(OP);
        desk.contribute{value: 5}();
        vm.prank(ALICE);
        desk.take(2);
        require(desk.sharesOf(ALICE) == 8, "fractional share must be charged");
        require(desk.totalShares() == 8 && desk.totalAssets() == 13);
    }

    function testAccountWithoutSharesCannotTakeSmallAmount() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(ALICE, 10);
        vm.prank(ALICE);
        desk.stake{value: 10}();
        vm.deal(OP, 10);
        vm.prank(OP);
        desk.contribute{value: 10}();
        vm.prank(BOB);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        desk.take(1);
        require(desk.totalAssets() == 20 && desk.totalShares() == 10);
    }
}
