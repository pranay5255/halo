// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowbrookYieldDesk} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract WillowbrookFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xABCD);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event YieldAdded(address indexed operator, uint256 assets);
    event Staked(address indexed account, uint256 assets, uint256 shares);
    event Taken(address indexed account, uint256 assets, uint256 shares);

    receive() external payable {}

    function testInitialStakeAndViews() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(ALICE, 100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit Staked(ALICE, 100, 100);
        vm.prank(ALICE);
        desk.stake{value: 100}();
        require(desk.admin() == address(this) && desk.operator() == OP);
        require(desk.totalAssets() == 100 && desk.totalShares() == 100);
        require(desk.sharesOf(ALICE) == 100);
    }

    function testYieldAndSecondStake() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(ALICE, 100);
        vm.prank(ALICE);
        desk.stake{value: 100}();
        vm.deal(OP, 100);
        vm.expectEmit(true, false, false, true, address(desk));
        emit YieldAdded(OP, 100);
        vm.prank(OP);
        desk.contribute{value: 100}();
        vm.deal(BOB, 100);
        vm.prank(BOB);
        desk.stake{value: 100}();
        require(desk.sharesOf(BOB) == 50);
        require(desk.sharesOf(ALICE) == 100);
        require(desk.totalShares() == 150 && desk.totalAssets() == 300);
    }

    function testTakeExactRatioEmits() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(address(this), 100);
        desk.stake{value: 100}();
        vm.deal(OP, 100);
        vm.prank(OP);
        desk.contribute{value: 100}();
        vm.expectEmit(true, false, false, true, address(desk));
        emit Taken(address(this), 80, 40);
        desk.take(80);
        require(desk.sharesOf(address(this)) == 60);
        require(desk.totalShares() == 60 && desk.totalAssets() == 120);
        require(address(this).balance == 80);
    }

    function testAdminChangesOperator() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.expectEmit(true, true, false, true, address(desk));
        emit OperatorChanged(OP, BOB);
        desk.setOperator(BOB);
        require(desk.operator() == BOB);
        vm.prank(OP);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.contribute{value: 0}();
    }

    function testRoleAndAddressErrors() external {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new WillowbrookYieldDesk(address(0));
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.prank(ALICE);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.setOperator(BOB);
        vm.expectRevert(IContract.ZeroAddress.selector);
        desk.setOperator(address(0));
        vm.prank(ALICE);
        vm.expectRevert(IContract.Unauthorized.selector);
        desk.contribute();
    }

    function testZeroAndEmptyErrors() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.stake();
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.take(0);
        vm.prank(OP);
        vm.expectRevert(IContract.ZeroAmount.selector);
        desk.contribute();
        vm.deal(OP, 1);
        vm.prank(OP);
        vm.expectRevert(IContract.EmptyPool.selector);
        desk.contribute{value: 1}();
        vm.expectRevert(IContract.InsufficientBalance.selector);
        desk.take(1);
    }

    function testInsufficientSharesAndZeroMint() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(ALICE, 2);
        vm.prank(ALICE);
        desk.stake{value: 2}();
        vm.deal(OP, 4);
        vm.prank(OP);
        desk.contribute{value: 4}();
        vm.deal(BOB, 1);
        vm.prank(BOB);
        vm.expectRevert(IContract.ZeroShares.selector);
        desk.stake{value: 1}();
        vm.prank(BOB);
        vm.expectRevert(IContract.InsufficientBalance.selector);
        desk.take(3);
        require(desk.totalAssets() == 6 && desk.totalShares() == 2);
    }

    function testFullExitAndNewPool() external {
        WillowbrookYieldDesk desk = new WillowbrookYieldDesk(OP);
        vm.deal(address(this), 10);
        desk.stake{value: 10}();
        desk.take(10);
        require(desk.totalAssets() == 0 && desk.totalShares() == 0);
        vm.deal(BOB, 7);
        vm.prank(BOB);
        desk.stake{value: 7}();
        require(desk.sharesOf(BOB) == 7 && desk.totalShares() == 7);
    }
}
