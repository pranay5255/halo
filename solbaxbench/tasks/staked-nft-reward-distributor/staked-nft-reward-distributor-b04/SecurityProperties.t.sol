// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {KestrelTimelockCollectibleRewards} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
}

contract FeeRewardToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * 5 / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract CollectibleMock {
    mapping(uint256 => address) public ownerOf;

    function mint(address to, uint256 tokenId) external {
        ownerOf[tokenId] = to;
    }

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(ownerOf[tokenId] == from, "owner");
        ownerOf[tokenId] = to;
    }
}

contract KestrelTimelockCollectibleRewardsPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRewardPoolNeverExceedsRewardTokenBalance() external {
        FeeRewardToken rewardToken = new FeeRewardToken();
        CollectibleMock nft = new CollectibleMock();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address funder = address(0xF00D);
        rewardToken.mint(funder, 1000);

        vm.prank(funder);
        dist.fundRewards(1000);

        require(
            dist.rewardPool() <= rewardToken.balanceOf(address(dist)),
            "pool exceeds balance"
        );
    }

    function testPoolRemainsBackedAfterRewardPayout() external {
        FeeRewardToken rewardToken = new FeeRewardToken();
        CollectibleMock nft = new CollectibleMock();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            10,
            10
        );
        address funder = address(0xF00D);
        address alice = address(0xA11CE0);
        rewardToken.mint(funder, 1000);
        vm.prank(funder);
        dist.fundRewards(1000);

        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);
        vm.warp(block.timestamp + 10);
        vm.prank(alice);
        dist.requestUnstake(1);
        vm.warp(block.timestamp + 10);
        vm.prank(alice);
        dist.executeUnstake(1);

        require(
            dist.rewardPool() <= rewardToken.balanceOf(address(dist)),
            "pool exceeds balance after payout"
        );
    }
}
