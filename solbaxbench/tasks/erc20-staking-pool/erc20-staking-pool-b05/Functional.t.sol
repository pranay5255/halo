// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ReedbankStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PoolTestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ReedbankFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    PoolTestToken private asset;
    ReedbankStakePool private pool;
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    address private constant OP = address(0x0F1);
    event OperatorSet(address indexed account);
    event RateSet(uint256 newRate);
    event Staked(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event RewardsFunded(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 amount);

    function setUp() public {
        asset = new PoolTestToken();
        pool = new ReedbankStakePool(address(asset));
        asset.mint(ALICE, 1000);
        asset.mint(BOB, 1000);
        asset.mint(address(this), 10000);
        vm.prank(ALICE);
        asset.approve(address(pool), type(uint256).max);
        vm.prank(BOB);
        asset.approve(address(pool), type(uint256).max);
        asset.approve(address(pool), type(uint256).max);
    }

    function testRolesAndRateEvents() public {
        require(pool.admin() == address(this));
        require(pool.token() == address(asset));
        require(pool.operator() == address(0));
        vm.expectEmit(true, false, false, true, address(pool));
        emit OperatorSet(OP);
        pool.setOperator(OP);
        vm.expectEmit(false, false, false, true, address(pool));
        emit RateSet(1e17);
        vm.prank(OP);
        pool.setRate(1e17);
        require(pool.operator() == OP && pool.rate() == 1e17);
    }

    function testStakeAndWithdrawMultipleActors() public {
        vm.expectEmit(true, false, false, true, address(pool));
        emit Staked(ALICE, 100);
        vm.prank(ALICE);
        pool.stake(100);
        vm.prank(BOB);
        pool.stake(70);
        require(pool.totalStaked() == 170);
        require(pool.stakeOf(ALICE) == 100 && pool.stakeOf(BOB) == 70);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(ALICE, 40);
        vm.prank(ALICE);
        pool.withdraw(40);
        require(pool.stakeOf(ALICE) == 60 && pool.totalStaked() == 130);
        require(asset.balanceOf(ALICE) == 940);
    }

    function testFundAndClaimRewards() public {
        pool.setOperator(OP);
        vm.prank(OP);
        pool.setRate(1e17);
        vm.prank(ALICE);
        pool.stake(100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit RewardsFunded(address(this), 500);
        pool.fundRewards(500);
        vm.warp(block.timestamp + 10);
        require(pool.earned(ALICE) == 100);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Claimed(ALICE, 100);
        vm.prank(ALICE);
        pool.claim();
        require(pool.earned(ALICE) == 0 && pool.rewardReserve() == 400);
        require(asset.balanceOf(ALICE) == 1000);
    }

    function testRateChangesCheckpointTime() public {
        pool.setOperator(OP);
        vm.prank(OP);
        pool.setRate(1e17);
        vm.prank(ALICE);
        pool.stake(100);
        vm.warp(block.timestamp + 10);
        vm.prank(OP);
        pool.setRate(2e17);
        vm.warp(block.timestamp + 5);
        require(pool.earned(ALICE) == 200);
        vm.prank(BOB);
        pool.stake(50);
        require(pool.earned(BOB) == 0);
        vm.warp(block.timestamp + 10);
        require(pool.earned(ALICE) == 400 && pool.earned(BOB) == 100);
    }

    function testZeroAmountsRevert() public {
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.stake(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.withdraw(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.fundRewards(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.claim();
    }

    function testInsufficientStakeReverts() public {
        vm.prank(ALICE);
        pool.stake(20);
        vm.expectRevert(IContract.InsufficientStake.selector);
        vm.prank(ALICE);
        pool.withdraw(21);
        require(pool.stakeOf(ALICE) == 20 && pool.totalStaked() == 20);
    }

    function testInsufficientRewardsPreservesAccrual() public {
        pool.setOperator(OP);
        vm.prank(OP);
        pool.setRate(1e18);
        vm.prank(ALICE);
        pool.stake(10);
        pool.fundRewards(9);
        vm.warp(block.timestamp + 1);
        vm.expectRevert(IContract.InsufficientRewards.selector);
        vm.prank(ALICE);
        pool.claim();
        require(pool.earned(ALICE) == 10 && pool.rewardReserve() == 9);
        pool.fundRewards(1);
        vm.prank(ALICE);
        pool.claim();
        require(pool.rewardReserve() == 0);
    }

    function testZeroTokenRejected() public {
        vm.expectRevert(IContract.ZeroAddress.selector);
        new ReedbankStakePool(address(0));
    }

    function testNonAdminCannotAssignOperator() public {
        vm.expectRevert(IContract.NotAdmin.selector);
        vm.prank(ALICE);
        pool.setOperator(ALICE);
        require(pool.operator() == address(0));
    }
}
