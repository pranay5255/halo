// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MosaicStakeRewards} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
}

contract PropertyCollectible {
    mapping(uint256 => address) private owners;
    mapping(uint256 => address) private approvals;
    function mint(address owner, uint256 id) external { require(owners[id] == address(0)); owners[id] = owner; }
    function approve(address spender, uint256 id) external { require(owners[id] == msg.sender); approvals[id] = spender; }
    function transferFrom(address from, address to, uint256 id) external {
        require(owners[id] == from && (msg.sender == from || approvals[id] == msg.sender));
        owners[id] = to;
        delete approvals[id];
    }
    function ownerOf(uint256 id) external view returns (address) { return owners[id]; }
}

contract RewardCallbackAttacker {
    MosaicStakeRewards private immutable rewards;
    bool private attempted;

    constructor(MosaicStakeRewards rewards_) { rewards = rewards_; }
    function prepare(PropertyCollectible nft, uint256 id) external {
        nft.approve(address(rewards), id);
        rewards.stake(id);
    }
    function request(uint256 id) external { rewards.requestReward(id); }
    function execute(uint256 id) external { rewards.executeReward(id); }
    receive() external payable {
        if (!attempted) {
            attempted = true;
            try rewards.executeReward(1) {} catch {}
        }
    }
}

contract MosaicStakeRewardsPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testOneRequestPaysAtMostOnceDuringCallback() external {
        vm.warp(1000);
        PropertyCollectible nft = new PropertyCollectible();
        MosaicStakeRewards rewards = new MosaicStakeRewards(address(nft), 1 ether);
        RewardCallbackAttacker recipient = new RewardCallbackAttacker(rewards);
        nft.mint(address(recipient), 1);
        recipient.prepare(nft, 1);
        vm.warp(1001);
        recipient.request(1);
        vm.deal(address(this), 2 ether);
        rewards.fund{value: 2 ether}();
        recipient.execute(1);
        require(address(recipient).balance == 1 ether, "request paid more than once");
        require(address(rewards).balance == 1 ether, "unexpected payout");
        (,, uint256 pending) = rewards.stakeInfo(1);
        require(pending == 0, "request not cleared");
    }

    function testUnfundedRequestCannotTrapTheCollectible() external {
        vm.warp(1000);
        PropertyCollectible nft = new PropertyCollectible();
        MosaicStakeRewards rewards = new MosaicStakeRewards(address(nft), 1 ether);
        address staker = address(0x5717);
        nft.mint(staker, 5);
        vm.prank(staker);
        nft.approve(address(rewards), 5);
        vm.prank(staker);
        rewards.stake(5);
        vm.warp(1002);
        vm.prank(staker);
        rewards.requestReward(5);

        vm.expectRevert(IContract.InsufficientFunds.selector);
        vm.prank(staker);
        rewards.executeReward(5);

        vm.prank(staker);
        rewards.cancelReward(5);
        vm.prank(staker);
        rewards.unstake(5);
        require(nft.ownerOf(5) == staker, "an unfunded request must never trap the staked collectible");
        (address owner, , uint256 pending) = rewards.stakeInfo(5);
        require(owner == address(0) && pending == 0, "the stake record must be cleared");
        require(address(rewards).balance == 0, "no reward must be paid without funding");
    }
}
