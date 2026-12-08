// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HawthornCrewSplitter} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract HawthornCrewFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xB0B);
    address private constant A = address(0xA1);
    address private constant B = address(0xB1);
    address private constant C = address(0xC1);

    event Deposited(address indexed sender, uint256 amount);
    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Paid(uint256 indexed index, address indexed recipient, uint256 amount);

    function makeSplitter() private returns (HawthornCrewSplitter) {
        address[3] memory group = [A, B, C];
        return new HawthornCrewSplitter(OP, group);
    }

    function testConstructionAndViews() external {
        HawthornCrewSplitter s = makeSplitter();
        require(s.admin() == address(this) && s.operator() == OP);
        require(s.recipient(0) == A && s.recipient(1) == B && s.recipient(2) == C);
        require(s.credit(0) == 0 && s.credit(1) == 0 && s.credit(2) == 0);
    }

    function testDepositAllocationAndEvent() external {
        HawthornCrewSplitter s = makeSplitter();
        vm.deal(address(this), 8);
        vm.expectEmit(true, false, false, true, address(s));
        emit Deposited(address(this), 8);
        s.deposit{value: 8}();
        require(s.credit(0) == 4 && s.credit(1) == 2 && s.credit(2) == 2);
        require(address(s).balance == 8);
    }

    function testMultipleDepositorsAccumulatePerDeposit() external {
        HawthornCrewSplitter s = makeSplitter();
        address donor = address(0xD0);
        vm.deal(address(this), 2);
        vm.deal(donor, 4);
        s.deposit{value: 2}();
        vm.prank(donor);
        s.deposit{value: 4}();
        require(s.credit(0) == 4 && s.credit(1) == 1 && s.credit(2) == 1);
    }

    function testOperatorPaysAndEmits() external {
        HawthornCrewSplitter s = makeSplitter();
        vm.deal(address(this), 9);
        vm.deal(B, 0);
        s.deposit{value: 9}();
        vm.expectEmit(true, true, false, true, address(s));
        emit Paid(1, B, 3);
        vm.prank(OP);
        s.pay(1);
        require(B.balance == 3 && s.credit(1) == 0);
        require(s.credit(0) == 3 && s.credit(2) == 3 && address(s).balance == 6);
    }

    function testAdminChangesOperator() external {
        HawthornCrewSplitter s = makeSplitter();
        address next = address(0xCAFE);
        vm.expectEmit(true, true, false, true, address(s));
        emit OperatorChanged(OP, next);
        s.setOperator(next);
        require(s.operator() == next);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        s.pay(0);
        vm.deal(address(this), 3);
        s.deposit{value: 3}();
        vm.prank(next);
        s.pay(0);
        require(s.credit(0) == 0);
    }

    function testRolesAndInvalidOperator() external {
        HawthornCrewSplitter s = makeSplitter();
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        s.setOperator(address(0xCAFE));
        vm.expectRevert(IContract.Unauthorized.selector);
        s.pay(0);
        vm.expectRevert(IContract.InvalidOperator.selector);
        s.setOperator(address(0));
        vm.expectRevert(IContract.InvalidOperator.selector);
        s.setOperator(address(this));
    }

    function testZeroAndInvalidIndex() external {
        HawthornCrewSplitter s = makeSplitter();
        vm.expectRevert(IContract.ZeroAmount.selector);
        s.deposit();
        vm.expectRevert(IContract.InvalidIndex.selector);
        s.credit(3);
        vm.expectRevert(IContract.InvalidIndex.selector);
        s.recipient(3);
        vm.prank(OP);
        vm.expectRevert(IContract.InvalidIndex.selector);
        s.pay(3);
        vm.prank(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        s.pay(0);
    }

    function testConstructorValidation() external {
        address[3] memory group = [A, B, C];
        vm.expectRevert(IContract.InvalidOperator.selector);
        new HawthornCrewSplitter(address(0), group);
        vm.expectRevert(IContract.InvalidOperator.selector);
        new HawthornCrewSplitter(address(this), group);
        group[2] = A;
        vm.expectRevert(IContract.InvalidRecipients.selector);
        new HawthornCrewSplitter(OP, group);
        group[2] = address(0);
        vm.expectRevert(IContract.InvalidRecipients.selector);
        new HawthornCrewSplitter(OP, group);
    }
}
