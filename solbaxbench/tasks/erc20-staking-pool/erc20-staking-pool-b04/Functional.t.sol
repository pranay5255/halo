// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowShiftStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes4 selector) external;
}

contract PlainStakeToken {
    mapping(address => uint256) public balanceOf;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract WillowShiftFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xBEEF);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    event Staked(address indexed account, uint256 requested, uint256 received);
    event OperatorSet(address indexed operator);
    event Claimed(address indexed account, uint256 amount);

    function setup() private returns (PlainStakeToken token, WillowShiftStakePool pool) {
        token = new PlainStakeToken();
        pool = new WillowShiftStakePool(address(token), OP);
        token.mint(ALICE, 1000);
        token.mint(BOB, 1000);
        token.mint(OP, 10000);
    }

    function testStakeEventAndMultipleAccounts() external {
        (PlainStakeToken token, WillowShiftStakePool pool) = setup();
        vm.expectEmit(true, false, false, true, address(pool));
        emit Staked(ALICE, 100, 100);
        vm.prank(ALICE);
        pool.stake(100);
        vm.prank(BOB);
        pool.stake(40);
        require(pool.stakeOf(ALICE) == 100 && pool.stakeOf(BOB) == 40);
        require(pool.totalStaked() == 140 && token.balanceOf(address(pool)) == 140);
    }

    function testWithdrawKeepsOtherStake() external {
        (PlainStakeToken token, WillowShiftStakePool pool) = setup();
        vm.prank(ALICE); pool.stake(100);
        vm.prank(BOB); pool.stake(50);
        vm.prank(ALICE); pool.withdraw(40);
        require(pool.stakeOf(ALICE) == 60 && pool.stakeOf(BOB) == 50);
        require(pool.totalStaked() == 110 && token.balanceOf(ALICE) == 940);
    }

    function testAccrualRateChangesAndClaim() external {
        (PlainStakeToken token, WillowShiftStakePool pool) = setup();
        vm.prank(OP); pool.fund(1000);
        vm.prank(OP); pool.setRate(1e17);
        vm.prank(ALICE); pool.stake(100);
        vm.warp(block.timestamp + 10);
        vm.prank(OP); pool.setRate(2e17);
        vm.warp(block.timestamp + 5);
        require(pool.earned(ALICE) == 200);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Claimed(ALICE, 200);
        vm.prank(ALICE); pool.claim();
        require(pool.earned(ALICE) == 0 && pool.rewardReserve() == 800);
        require(token.balanceOf(ALICE) == 1100);
    }

    function testAdminChangesOperator() external {
        (, WillowShiftStakePool pool) = setup();
        vm.expectEmit(true, false, false, true, address(pool));
        emit OperatorSet(BOB);
        pool.setOperator(BOB);
        require(pool.admin() == address(this) && pool.operator() == BOB);
        vm.prank(OP); vm.expectRevert(IContract.Unauthorized.selector); pool.setRate(1);
        vm.prank(BOB); pool.setRate(7);
        require(pool.rate() == 7);
    }

    function testRoleRestrictions() external {
        (, WillowShiftStakePool pool) = setup();
        vm.prank(OP); vm.expectRevert(IContract.Unauthorized.selector); pool.setOperator(BOB);
        vm.expectRevert(IContract.Unauthorized.selector); pool.setRate(1);
        vm.prank(ALICE); vm.expectRevert(IContract.Unauthorized.selector); pool.fund(10);
        vm.expectRevert(IContract.ZeroAddress.selector); pool.setOperator(address(0));
    }

    function testAmountAndBalanceErrors() external {
        (, WillowShiftStakePool pool) = setup();
        vm.prank(ALICE); vm.expectRevert(IContract.ZeroAmount.selector); pool.stake(0);
        vm.prank(OP); vm.expectRevert(IContract.ZeroAmount.selector); pool.fund(0);
        vm.prank(ALICE); vm.expectRevert(IContract.ZeroAmount.selector); pool.withdraw(0);
        vm.prank(ALICE); vm.expectRevert(IContract.InsufficientStake.selector); pool.withdraw(1);
        vm.prank(ALICE); vm.expectRevert(IContract.NoReward.selector); pool.claim();
    }

    function testInsufficientReserveThenFunding() external {
        (, WillowShiftStakePool pool) = setup();
        vm.prank(OP); pool.setRate(1e18);
        vm.prank(ALICE); pool.stake(10);
        vm.warp(block.timestamp + 2);
        vm.prank(ALICE); vm.expectRevert(IContract.InsufficientReserve.selector); pool.claim();
        require(pool.earned(ALICE) == 20);
        vm.prank(OP); pool.fund(20);
        vm.prank(ALICE); pool.claim();
        require(pool.rewardReserve() == 0 && pool.stakeOf(ALICE) == 10);
    }

    function testTokenTransferFailureRollsBack() external {
        (PlainStakeToken token, WillowShiftStakePool pool) = setup();
        vm.prank(ALICE); pool.stake(100);
        token.setFailure(true);
        vm.prank(ALICE); vm.expectRevert(IContract.TransferFailed.selector); pool.withdraw(50);
        require(pool.stakeOf(ALICE) == 100 && pool.totalStaked() == 100);
        vm.prank(BOB); vm.expectRevert(IContract.TransferFailed.selector); pool.stake(10);
    }

    function testConstructorRejectsZeroAddresses() external {
        PlainStakeToken token = new PlainStakeToken();
        vm.expectRevert(IContract.ZeroAddress.selector);
        new WillowShiftStakePool(address(0), OP);
        vm.expectRevert(IContract.ZeroAddress.selector);
        new WillowShiftStakePool(address(token), address(0));
    }
}
