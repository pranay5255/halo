// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MeadowExitStaking} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount);
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount && allowance[from][msg.sender] >= amount);
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MeadowExitFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Staked(address indexed account, uint256 amount);
    event ExitRequested(address indexed account, uint256 amount, uint256 readyAt);
    event ExitExecuted(address indexed account, uint256 amount);
    event RewardClaimed(address indexed account, uint256 amount);

    function setup() private returns (FunctionalToken t, MeadowExitStaking p) {
        t = new FunctionalToken();
        p = new MeadowExitStaking(address(t));
        t.mint(address(this), 1000);
        t.approve(address(p), 1000);
    }

    function testStakeAndEvent() external {
        (FunctionalToken t, MeadowExitStaking p) = setup();
        vm.expectEmit(true, false, false, true, address(p));
        emit Staked(address(this), 100);
        p.stake(100);
        require(p.stakeOf(address(this)) == 100 && t.balanceOf(address(p)) == 100);
        require(p.token() == address(t));
    }

    function testExitFlowAndEvents() external {
        (FunctionalToken t, MeadowExitStaking p) = setup();
        p.stake(100);
        uint256 ready = block.timestamp + 1 days;
        vm.expectEmit(true, false, false, true, address(p));
        emit ExitRequested(address(this), 40, ready);
        p.requestExit(40);
        (uint256 amount, uint256 at) = p.exitOf(address(this));
        require(amount == 40 && at == ready && p.stakeOf(address(this)) == 60);
        vm.warp(ready);
        vm.expectEmit(true, false, false, true, address(p));
        emit ExitExecuted(address(this), 40);
        p.executeExit();
        (amount, at) = p.exitOf(address(this));
        require(amount == 0 && at == 0 && t.balanceOf(address(this)) == 940);
    }

    function testRewardAndEvent() external {
        (FunctionalToken t, MeadowExitStaking p) = setup();
        t.mint(address(p), 100);
        p.stake(100);
        vm.warp(block.timestamp + 1 days);
        require(p.rewardOf(address(this)) == 100);
        vm.expectEmit(true, false, false, true, address(p));
        emit RewardClaimed(address(this), 100);
        p.claimReward();
        require(p.rewardOf(address(this)) == 0 && t.balanceOf(address(this)) == 1000);
    }

    function testSeparateActorsAndPendingDoesNotEarn() external {
        (FunctionalToken t, MeadowExitStaking p) = setup();
        address other = address(0xBEEF);
        t.mint(other, 200);
        vm.prank(other);
        t.approve(address(p), 200);
        p.stake(100);
        vm.prank(other);
        p.stake(200);
        vm.warp(block.timestamp + 1 days);
        p.requestExit(100);
        vm.warp(block.timestamp + 1 days);
        require(p.rewardOf(address(this)) == 100);
        require(p.rewardOf(other) == 400);
        require(p.stakeOf(other) == 200 && p.stakeOf(address(this)) == 0);
    }

    function testExitErrors() external {
        (, MeadowExitStaking p) = setup();
        vm.expectRevert(IContract.NoExit.selector);
        p.executeExit();
        vm.expectRevert(IContract.ZeroAmount.selector);
        p.requestExit(0);
        vm.expectRevert(IContract.InsufficientStake.selector);
        p.requestExit(1);
        p.stake(10);
        p.requestExit(5);
        vm.expectRevert(IContract.PendingExit.selector);
        p.requestExit(1);
        vm.expectRevert(IContract.NotReady.selector);
        p.executeExit();
    }

    function testZeroStakeAndReward() external {
        (, MeadowExitStaking p) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        p.stake(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        p.claimReward();
    }

    function testCheckpointRounding() external {
        (, MeadowExitStaking p) = setup();
        p.stake(1);
        vm.warp(block.timestamp + 12 hours);
        p.stake(1);
        vm.warp(block.timestamp + 12 hours);
        require(p.rewardOf(address(this)) == 1);
    }

    function testInvalidToken() external {
        vm.expectRevert(IContract.InvalidToken.selector);
        new MeadowExitStaking(address(0));
    }
}
