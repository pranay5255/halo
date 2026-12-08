// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {RookeryOrderEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract RookeryPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testSettlementRejectsValuesBeyondUint64() external {
        address buyer = address(0xB001);
        address seller = address(0xB002);
        address operator = address(0xB003);
        RookeryOrderEscrow e = new RookeryOrderEscrow(operator);
        vm.deal(buyer, 10);
        vm.prank(buyer);
        e.deposit{value: 10}();
        vm.prank(buyer);
        uint256 id = e.openOrder(seller, 10);
        vm.prank(operator);
        vm.expectRevert(IContract.AmountTooLarge.selector);
        e.settle(id, uint256(type(uint64).max) + 2);
        (,, uint64 remaining) = e.order(id);
        require(remaining == 10 && e.creditOf(seller) == 0);
    }
}
