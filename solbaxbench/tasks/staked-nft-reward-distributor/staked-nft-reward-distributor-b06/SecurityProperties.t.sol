// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OakleafBatchCollectibleRewards} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
}

contract FalseReturnRewardToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address, uint256) external returns (bool) {
        return false;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        uint256 allowed = allowances[from][msg.sender];
        require(allowed >= value, "allow");
        require(balances[from] >= value, "bal");
        allowances[from][msg.sender] = allowed - value;
        balances[from] -= value;
        balances[to] += value;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract MockCollectible {
    mapping(uint256 => address) private owners;
    mapping(address => mapping(address => bool)) private operatorApprovals;

    function mint(address to, uint256 tokenId) external {
        owners[tokenId] = to;
    }

    function setApprovalForAll(address operator, bool approved) external {
        operatorApprovals[msg.sender][operator] = approved;
    }

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(owners[tokenId] == from, "owner");
        require(msg.sender == from || operatorApprovals[from][msg.sender], "auth");
        owners[tokenId] = to;
    }
}

contract OakleafBatchCollectibleRewardsPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testClaimStoredRewardsMustPreserveBalanceWhenTokenTransferReturnsFalse() external {
        FalseReturnRewardToken reward = new FalseReturnRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 7);

        reward.mint(address(distributor), 1_000);
        nft.mint(address(this), 1);
        nft.setApprovalForAll(address(distributor), true);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        distributor.stakeBatch(ids);
        vm.warp(block.timestamp + 4);
        distributor.unstakeBatch(ids);

        uint256 beforeStored = distributor.storedClaimable(address(this));
        uint256 beforeUserBal = reward.balanceOf(address(this));
        uint256 beforeDistributorBal = reward.balanceOf(address(distributor));
        require(beforeStored == 28, "setup stored");

        try distributor.claimStoredRewards() {
        } catch {}

        require(distributor.storedClaimable(address(this)) == beforeStored, "stored claimable changed");
        require(reward.balanceOf(address(this)) == beforeUserBal, "user token balance changed");
        require(reward.balanceOf(address(distributor)) == beforeDistributorBal, "contract token balance changed");
    }

    function testBatchClaimMustNotResetAccrualWhenTokenTransferReturnsFalse() external {
        FalseReturnRewardToken reward = new FalseReturnRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 5);

        reward.mint(address(distributor), 1_000);
        nft.mint(address(this), 10);
        nft.mint(address(this), 11);
        nft.setApprovalForAll(address(distributor), true);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 10;
        ids[1] = 11;
        distributor.stakeBatch(ids);
        vm.warp(block.timestamp + 3);

        uint256 beforePending = distributor.pendingRewards(address(this), ids);
        uint256 beforeTs10 = distributor.accrualTimestamp(10);
        uint256 beforeTs11 = distributor.accrualTimestamp(11);
        require(beforePending == 30, "setup pending");

        try distributor.claimBatch(ids) {
        } catch {}

        require(distributor.pendingRewards(address(this), ids) == beforePending, "pending changed");
        require(distributor.accrualTimestamp(10) == beforeTs10, "ts10 changed");
        require(distributor.accrualTimestamp(11) == beforeTs11, "ts11 changed");
    }
}
