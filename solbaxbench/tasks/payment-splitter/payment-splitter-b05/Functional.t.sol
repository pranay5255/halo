// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowQuaySplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WillowQuayFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x101);
    address private constant FIRST = address(0x102);
    address private constant SECOND = address(0x103);
    event Allocated(uint256 amount, uint256 firstCredit, uint256 secondCredit);
    event OperatorChanged(address indexed previousOperator, address indexed nextOperator);
    event Claimed(address indexed account, uint256 amount);

    function makeSplitter() private returns (WillowQuaySplitter) {
        return new WillowQuaySplitter(OP, FIRST, SECOND, 2500);
    }

    function testConfiguration() external {
        WillowQuaySplitter s = makeSplitter();
        require(s.admin() == address(this) && s.operator() == OP);
        require(s.firstRecipient() == FIRST && s.secondRecipient() == SECOND);
        require(s.firstWeight() == 2500 && s.creditOf(FIRST) == 0);
    }

    function testAllocateEmitsAndAccumulates() external {
        WillowQuaySplitter s = makeSplitter();
        vm.deal(OP, 30000);
        vm.expectEmit(false, false, false, true, address(s));
        emit Allocated(10000, 2500, 7500);
        vm.prank(OP);
        s.allocate{value: 10000}();
        vm.prank(OP);
        s.allocate{value: 20000}();
        require(s.creditOf(FIRST) == 7500 && s.creditOf(SECOND) == 22500);
        require(address(s).balance == 30000);
    }

    function testClaimsByBothRecipients() external {
        WillowQuaySplitter s = makeSplitter();
        vm.deal(OP, 10000);
        vm.prank(OP);
        s.allocate{value: 10000}();
        uint256 beforeFirst = FIRST.balance;
        vm.expectEmit(true, false, false, true, address(s));
        emit Claimed(FIRST, 2500);
        vm.prank(FIRST);
        s.claim();
        require(FIRST.balance == beforeFirst + 2500 && s.creditOf(FIRST) == 0);
        uint256 beforeSecond = SECOND.balance;
        vm.prank(SECOND);
        s.claim();
        require(SECOND.balance == beforeSecond + 7500 && s.creditOf(SECOND) == 0);
        require(address(s).balance == 0);
    }

    function testAdminChangesOperator() external {
        WillowQuaySplitter s = makeSplitter();
        address next = address(0x104);
        vm.expectEmit(true, true, false, true, address(s));
        emit OperatorChanged(OP, next);
        s.setOperator(next);
        require(s.operator() == next);
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        s.allocate();
        vm.deal(next, 10000);
        vm.prank(next);
        s.allocate{value: 10000}();
        require(s.creditOf(FIRST) == 2500);
    }

    function testUnauthorizedRoleOperations() external {
        WillowQuaySplitter s = makeSplitter();
        vm.expectRevert(IContract.Unauthorized.selector);
        vm.prank(OP);
        s.setOperator(FIRST);
        vm.expectRevert(IContract.Unauthorized.selector);
        s.allocate();
    }

    function testZeroAmounts() external {
        WillowQuaySplitter s = makeSplitter();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(OP);
        s.allocate();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(FIRST);
        s.claim();
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new WillowQuaySplitter(OP, FIRST, FIRST, 2500);
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new WillowQuaySplitter(OP, FIRST, SECOND, 10000);
        WillowQuaySplitter s = makeSplitter();
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        s.setOperator(address(0));
    }
}
