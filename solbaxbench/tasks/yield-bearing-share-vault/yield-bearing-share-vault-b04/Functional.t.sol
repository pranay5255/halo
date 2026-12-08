// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SilverTideShareReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SilverTideFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0x1234);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event OperatorSet(address indexed operator);
    event Joined(address indexed account, uint256 assets, uint256 shares);
    event YieldAdded(address indexed operator, uint256 assets);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);

    function testConstructorAndOperatorChange() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        require(vault.admin() == address(this));
        require(vault.operator() == OP);
        vm.expectEmit(true, false, false, true, address(vault));
        emit OperatorSet(BOB);
        vault.setOperator(BOB);
        require(vault.operator() == BOB);
    }

    function testJoinEmitsAndCredits() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.deal(ALICE, 2 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit Joined(ALICE, 2 ether, 2 ether);
        vm.prank(ALICE);
        vault.join{value: 2 ether}();
        require(vault.sharesOf(ALICE) == 2 ether);
        require(vault.totalShares() == 2 ether);
        require(vault.assets() == 2 ether);
    }

    function testYieldAndProportionalJoin() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.deal(ALICE, 2 ether);
        vm.prank(ALICE);
        vault.join{value: 2 ether}();
        vm.deal(OP, 2 ether);
        vm.expectEmit(true, false, false, true, address(vault));
        emit YieldAdded(OP, 2 ether);
        vm.prank(OP);
        vault.addYield{value: 2 ether}();
        vm.deal(BOB, 2 ether);
        vm.prank(BOB);
        vault.join{value: 2 ether}();
        require(vault.sharesOf(ALICE) == 2 ether);
        require(vault.sharesOf(BOB) == 1 ether);
        require(vault.totalShares() == 3 ether);
        require(vault.assets() == 6 ether);
    }

    function testRedeemAfterYield() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.deal(ALICE, 2 ether);
        vm.prank(ALICE);
        vault.join{value: 2 ether}();
        vm.deal(OP, 2 ether);
        vm.prank(OP);
        vault.addYield{value: 2 ether}();
        vm.expectEmit(true, false, false, true, address(vault));
        emit Redeemed(ALICE, 1 ether, 2 ether);
        vm.prank(ALICE);
        vault.redeem(1 ether);
        require(ALICE.balance == 2 ether);
        require(vault.sharesOf(ALICE) == 1 ether);
        require(vault.totalShares() == 1 ether);
        require(vault.assets() == 2 ether);
    }

    function testRoleRestrictionsAndReplacement() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.prank(ALICE);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.setOperator(ALICE);
        vm.deal(ALICE, 1 ether);
        vm.prank(ALICE);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.addYield{value: 1 ether}();
        vault.setOperator(ALICE);
        vm.deal(OP, 1 ether);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        vault.addYield{value: 1 ether}();
    }

    function testZeroAddressAndEmptyPool() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new SilverTideShareReserve(address(0));
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        vault.setOperator(address(0));
        vm.deal(OP, 1 ether);
        vm.prank(OP);
        vm.expectRevert(IContract.EmptyPool.selector);
        vault.addYield{value: 1 ether}();
    }

    function testAmountAndBalanceErrors() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.join();
        vm.prank(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.addYield();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.redeem(0);
        vm.expectRevert(IContract.InsufficientShares.selector);
        vault.redeem(1);
    }

    function testRoundedJoinRejectsZeroShares() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(OP);
        vm.deal(ALICE, 1);
        vm.prank(ALICE);
        vault.join{value: 1}();
        vm.deal(OP, 2);
        vm.prank(OP);
        vault.addYield{value: 2}();
        vm.deal(BOB, 1);
        vm.prank(BOB);
        vm.expectRevert(IContract.ZeroAmount.selector);
        vault.join{value: 1}();
        require(vault.assets() == 3);
    }
}
