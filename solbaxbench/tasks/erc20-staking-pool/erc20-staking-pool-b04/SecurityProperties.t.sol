// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowShiftStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract FeeStakeToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount - amount / 10;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount - amount / 10;
        return true;
    }
}

contract WillowShiftPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant OP = address(0xBEEF);
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);

    function testReceivedPrincipalAndReserveRemainBacked() external {
        FeeStakeToken token = new FeeStakeToken();
        WillowShiftStakePool pool = new WillowShiftStakePool(address(token), OP);
        token.mint(OP, 1000);
        token.mint(ALICE, 1000);
        token.mint(BOB, 500);
        vm.prank(OP); pool.fund(1000);
        vm.prank(ALICE); pool.stake(1000);
        vm.prank(BOB); pool.stake(500);
        require(pool.rewardReserve() == 900, "reserve must reflect receipt");
        require(pool.stakeOf(ALICE) == 900 && pool.stakeOf(BOB) == 450, "principal must reflect receipt");
        require(pool.totalStaked() == 1350, "incorrect total principal");
        require(token.balanceOf(address(pool)) >= pool.totalStaked() + pool.rewardReserve(), "liabilities exceed holdings");
        vm.prank(ALICE); pool.withdraw(900);
        vm.prank(BOB); pool.withdraw(450);
        require(pool.totalStaked() == 0 && token.balanceOf(address(pool)) == pool.rewardReserve());
    }

    function testRewardsUseReceivedStake() external {
        FeeStakeToken token = new FeeStakeToken();
        WillowShiftStakePool pool = new WillowShiftStakePool(address(token), OP);
        token.mint(OP, 1000);
        token.mint(ALICE, 1000);
        vm.prank(OP); pool.fund(1000);
        vm.prank(OP); pool.setRate(1e17);
        vm.prank(ALICE); pool.stake(1000);
        vm.warp(block.timestamp + 2);
        require(pool.earned(ALICE) == 180, "reward must use received principal");
        vm.prank(ALICE); pool.claim();
        require(pool.rewardReserve() == 720);
        require(token.balanceOf(address(pool)) == pool.totalStaked() + pool.rewardReserve());
    }
}
