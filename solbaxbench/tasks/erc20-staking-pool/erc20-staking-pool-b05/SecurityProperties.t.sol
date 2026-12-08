// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ReedbankStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract ReedbankPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOnlyOperatorCanChangeRateEvenWhenAdminOrStrangerCalls() public {
        ReedbankStakePool pool = new ReedbankStakePool(address(0x1234));
        address operatorAccount = address(0x0F1);
        address stranger = address(0xB0B);
        pool.setOperator(operatorAccount);
        vm.prank(operatorAccount);
        pool.setRate(7);

        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(stranger);
        pool.setRate(100);
        require(pool.rate() == 7);

        vm.expectRevert(IContract.NotOperator.selector);
        pool.setRate(200);
        require(pool.rate() == 7);

        pool.setOperator(address(0));
        vm.expectRevert(IContract.NotOperator.selector);
        vm.prank(operatorAccount);
        pool.setRate(300);
        require(pool.rate() == 7);
    }
}
