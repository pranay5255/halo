// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MosaicStakeRewards} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalCollectible {
    mapping(uint256 => address) public ownerOf;
    mapping(uint256 => address) public approved;

    function mint(address owner, uint256 id) external { require(ownerOf[id] == address(0)); ownerOf[id] = owner; }
    function approve(address spender, uint256 id) external { require(ownerOf[id] == msg.sender); approved[id] = spender; }
    function transferFrom(address from, address to, uint256 id) external {
        require(ownerOf[id] == from && (msg.sender == from || approved[id] == msg.sender));
        ownerOf[id] = to;
        delete approved[id];
    }
}

contract RejectingStaker {
    function prepare(FunctionalCollectible nft, MosaicStakeRewards rewards, uint256 id) external {
        nft.approve(address(rewards), id);
        rewards.stake(id);
    }
    function request(MosaicStakeRewards rewards, uint256 id) external { rewards.requestReward(id); }
    function execute(MosaicStakeRewards rewards, uint256 id) external { rewards.executeReward(id); }
    receive() external payable { revert(); }
}

contract MosaicStakeRewardsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    FunctionalCollectible private nft;
    MosaicStakeRewards private rewards;
    address private alice = address(0xA11CE);
    address private bob = address(0xB0B);

    event Funded(address indexed sender, uint256 amount);
    event Staked(address indexed staker, uint256 indexed id);
    event RewardRequested(address indexed staker, uint256 indexed id, uint256 amount);
    event RewardPaid(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);
    event RewardCancelled(address indexed staker, uint256 indexed id, uint256 amount);

    function setUp() public {
        vm.warp(1000);
        nft = new FunctionalCollectible();
        rewards = new MosaicStakeRewards(address(nft), 1 ether);
        vm.deal(address(this), 100 ether);
    }

    function stakeFor(address owner, uint256 id) private {
        nft.mint(owner, id);
        vm.prank(owner);
        nft.approve(address(rewards), id);
        vm.prank(owner);
        rewards.stake(id);
    }

    function testFundingAndZeroFunding() external {
        vm.expectEmit(true, false, false, true, address(rewards));
        emit Funded(address(this), 3 ether);
        rewards.fund{value: 3 ether}();
        require(address(rewards).balance == 3 ether);
        vm.expectRevert(IContract.ZeroAmount.selector);
        rewards.fund();
    }

    function testStakeEmitsAndRecords() external {
        nft.mint(alice, 7);
        vm.prank(alice);
        nft.approve(address(rewards), 7);
        vm.expectEmit(true, true, false, true, address(rewards));
        emit Staked(alice, 7);
        vm.prank(alice);
        rewards.stake(7);
        (address owner, uint256 timestamp, uint256 pending) = rewards.stakeInfo(7);
        require(owner == alice && timestamp == 1000 && pending == 0);
        require(nft.ownerOf(7) == address(rewards));
        vm.expectRevert(IContract.AlreadyStaked.selector);
        vm.prank(bob);
        rewards.stake(7);
    }

    function testRequestAndExecuteEmissions() external {
        stakeFor(alice, 1);
        rewards.fund{value: 10 ether}();
        vm.warp(1003);
        vm.expectEmit(true, true, false, true, address(rewards));
        emit RewardRequested(alice, 1, 3 ether);
        vm.prank(alice);
        rewards.requestReward(1);
        (address owner, uint256 timestamp, uint256 pending) = rewards.stakeInfo(1);
        require(owner == alice && timestamp == 1003 && pending == 3 ether);
        uint256 beforeBalance = alice.balance;
        vm.expectEmit(true, true, false, true, address(rewards));
        emit RewardPaid(alice, 1, 3 ether);
        vm.prank(alice);
        rewards.executeReward(1);
        (,, pending) = rewards.stakeInfo(1);
        require(pending == 0 && alice.balance == beforeBalance + 3 ether);
        require(address(rewards).balance == 7 ether);
    }

    function testMultipleActorsAndIntervals() external {
        stakeFor(alice, 1);
        vm.warp(1002);
        stakeFor(bob, 2);
        vm.warp(1005);
        vm.prank(alice);
        rewards.requestReward(1);
        vm.prank(bob);
        rewards.requestReward(2);
        (,, uint256 a) = rewards.stakeInfo(1);
        (,, uint256 b) = rewards.stakeInfo(2);
        require(a == 5 ether && b == 3 ether);
        rewards.fund{value: 10 ether}();
        vm.prank(bob);
        rewards.executeReward(2);
        vm.warp(1007);
        vm.prank(bob);
        rewards.requestReward(2);
        (,, b) = rewards.stakeInfo(2);
        require(b == 2 ether);
        (,, a) = rewards.stakeInfo(1);
        require(a == 5 ether);
    }

    function testRequestFailures() external {
        stakeFor(alice, 1);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(bob);
        rewards.requestReward(1);
        vm.expectRevert(IContract.NothingAccrued.selector);
        vm.prank(alice);
        rewards.requestReward(1);
        vm.warp(1001);
        vm.prank(alice);
        rewards.requestReward(1);
        vm.expectRevert(IContract.PendingReward.selector);
        vm.prank(alice);
        rewards.requestReward(1);
        vm.expectRevert(IContract.PendingReward.selector);
        vm.prank(alice);
        rewards.unstake(1);
    }

    function testExecuteFailuresAndRetry() external {
        stakeFor(alice, 1);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(bob);
        rewards.executeReward(1);
        vm.expectRevert(IContract.NoRequest.selector);
        vm.prank(alice);
        rewards.executeReward(1);
        vm.warp(1002);
        vm.prank(alice);
        rewards.requestReward(1);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        vm.prank(alice);
        rewards.executeReward(1);
        (,, uint256 pending) = rewards.stakeInfo(1);
        require(pending == 2 ether);
        rewards.fund{value: 2 ether}();
        vm.prank(alice);
        rewards.executeReward(1);
        (,, pending) = rewards.stakeInfo(1);
        require(pending == 0);
    }

    function testUnstakeForfeitsAccrualAndClearsRecord() external {
        stakeFor(alice, 9);
        vm.warp(1008);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(bob);
        rewards.unstake(9);
        vm.expectEmit(true, true, false, true, address(rewards));
        emit Unstaked(alice, 9);
        vm.prank(alice);
        rewards.unstake(9);
        (address owner, uint256 timestamp, uint256 pending) = rewards.stakeInfo(9);
        require(owner == address(0) && timestamp == 0 && pending == 0);
        require(nft.ownerOf(9) == alice);
    }

    function testPaymentRejectionPreservesRequest() external {
        RejectingStaker recipient = new RejectingStaker();
        nft.mint(address(recipient), 4);
        recipient.prepare(nft, rewards, 4);
        vm.warp(1001);
        recipient.request(rewards, 4);
        rewards.fund{value: 1 ether}();
        vm.expectRevert(IContract.PaymentFailed.selector);
        recipient.execute(rewards, 4);
        (,, uint256 pending) = rewards.stakeInfo(4);
        require(pending == 1 ether && address(rewards).balance == 1 ether);
    }

    function testInvalidConfiguration() external {
        vm.expectRevert(IContract.InvalidConfig.selector);
        new MosaicStakeRewards(address(0), 1);
        vm.expectRevert(IContract.InvalidConfig.selector);
        new MosaicStakeRewards(address(nft), 0);
    }

    function testCancelRewardAllowsUnstakeWhileUnfunded() external {
        stakeFor(alice, 11);
        vm.warp(1001);
        vm.prank(alice);
        rewards.requestReward(11);
        vm.expectRevert(IContract.InsufficientFunds.selector);
        vm.prank(alice);
        rewards.executeReward(11);
        vm.expectEmit(true, true, false, true, address(rewards));
        emit RewardCancelled(alice, 11, 1 ether);
        vm.prank(alice);
        rewards.cancelReward(11);
        (,, uint256 pending) = rewards.stakeInfo(11);
        require(pending == 0);
        vm.prank(alice);
        rewards.unstake(11);
        require(nft.ownerOf(11) == alice);
        require(address(rewards).balance == 0);
    }

    function testCancelRewardFailures() external {
        stakeFor(alice, 12);
        vm.expectRevert(IContract.NotStaker.selector);
        vm.prank(bob);
        rewards.cancelReward(12);
        vm.expectRevert(IContract.NoRequest.selector);
        vm.prank(alice);
        rewards.cancelReward(12);
        vm.warp(1001);
        vm.prank(alice);
        rewards.requestReward(12);
        vm.prank(alice);
        rewards.cancelReward(12);
        vm.expectRevert(IContract.NoRequest.selector);
        vm.prank(alice);
        rewards.cancelReward(12);
    }
}
