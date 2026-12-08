// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {OakleafBatchCollectibleRewards} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function startPrank(address sender) external;
    function stopPrank() external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockRewardToken {
    string public name = "Reward";
    string public symbol = "RWD";
    uint8 public decimals = 18;

    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 value) external returns (bool) {
        require(balances[msg.sender] >= value, "bal");
        balances[msg.sender] -= value;
        balances[to] += value;
        return true;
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

    function ownerOf(uint256 tokenId) external view returns (address) {
        return owners[tokenId];
    }

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(owners[tokenId] == from, "owner");
        require(msg.sender == from || operatorApprovals[from][msg.sender], "auth");
        owners[tokenId] = to;
    }
}

contract OakleafBatchCollectibleRewardsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed staker, uint256 indexed tokenId);
    event Unstaked(address indexed staker, uint256 indexed tokenId, uint256 bankedReward);
    event RewardsClaimed(address indexed account, uint256 amount, uint256 tokenCount);
    event RewardFunding(address indexed funder, uint256 amount);

    function testStakeBatchTracksOwnershipAndEmits() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 2);

        nft.mint(address(this), 1);
        nft.mint(address(this), 2);
        nft.setApprovalForAll(address(distributor), true);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;

        vm.expectEmit(true, true, false, false, address(distributor));
        emit Staked(address(this), 1);
        vm.expectEmit(true, true, false, false, address(distributor));
        emit Staked(address(this), 2);
        distributor.stakeBatch(ids);

        require(distributor.stakerOf(1) == address(this), "staker 1");
        require(distributor.stakerOf(2) == address(this), "staker 2");
        require(distributor.totalStaked() == 2, "count");
        require(nft.ownerOf(1) == address(distributor), "owner 1");
        require(nft.ownerOf(2) == address(distributor), "owner 2");
        require(distributor.accrualTimestamp(1) == block.timestamp, "ts 1");
    }

    function testFundRewardsAndClaimBatchPaysAccruedAmount() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 3);

        reward.mint(address(this), 1_000);
        reward.approve(address(distributor), 1_000);
        vm.expectEmit(true, false, false, true, address(distributor));
        emit RewardFunding(address(this), 500);
        distributor.fundRewards(500);

        nft.mint(address(this), 11);
        nft.mint(address(this), 12);
        nft.setApprovalForAll(address(distributor), true);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 11;
        ids[1] = 12;
        distributor.stakeBatch(ids);

        vm.warp(block.timestamp + 10);

        vm.expectEmit(true, false, false, true, address(distributor));
        emit RewardsClaimed(address(this), 60, 2);
        distributor.claimBatch(ids);

        require(reward.balanceOf(address(this)) == 560, "paid");
        require(distributor.storedClaimable(address(this)) == 0, "stored cleared");
        require(distributor.pendingRewards(address(this), ids) == 0, "pending reset");
        require(distributor.accrualTimestamp(11) == block.timestamp, "ts updated");
    }

    function testUnstakeBatchBanksRewardsAndReturnsCollectibles() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 4);

        nft.mint(address(this), 21);
        nft.mint(address(this), 22);
        nft.setApprovalForAll(address(distributor), true);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 21;
        ids[1] = 22;
        distributor.stakeBatch(ids);

        vm.warp(block.timestamp + 7);

        vm.expectEmit(true, true, false, true, address(distributor));
        emit Unstaked(address(this), 21, 28);
        vm.expectEmit(true, true, false, true, address(distributor));
        emit Unstaked(address(this), 22, 28);
        distributor.unstakeBatch(ids);

        require(distributor.totalStaked() == 0, "count");
        require(distributor.storedClaimable(address(this)) == 56, "banked");
        require(distributor.stakerOf(21) == address(0), "cleared 21");
        require(distributor.accrualTimestamp(21) == 0, "ts cleared");
        require(nft.ownerOf(21) == address(this), "returned 21");
        require(nft.ownerOf(22) == address(this), "returned 22");
    }

    function testClaimStoredRewardsPaysPreviouslyBankedAmount() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 5);

        reward.mint(address(this), 1_000);
        reward.approve(address(distributor), 1_000);
        distributor.fundRewards(300);

        nft.mint(address(this), 31);
        nft.setApprovalForAll(address(distributor), true);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 31;
        distributor.stakeBatch(ids);

        vm.warp(block.timestamp + 6);
        distributor.unstakeBatch(ids);

        vm.expectEmit(true, false, false, true, address(distributor));
        emit RewardsClaimed(address(this), 30, 0);
        distributor.claimStoredRewards();

        require(reward.balanceOf(address(this)) == 730, "reward out");
        require(distributor.storedClaimable(address(this)) == 0, "stored zero");
    }

    function testMultipleActorsTrackedSeparately() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 2);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);

        nft.mint(alice, 41);
        nft.mint(bob, 42);

        vm.startPrank(alice);
        nft.setApprovalForAll(address(distributor), true);
        uint256[] memory aliceIds = new uint256[](1);
        aliceIds[0] = 41;
        distributor.stakeBatch(aliceIds);
        vm.stopPrank();

        vm.startPrank(bob);
        nft.setApprovalForAll(address(distributor), true);
        uint256[] memory bobIds = new uint256[](1);
        bobIds[0] = 42;
        distributor.stakeBatch(bobIds);
        vm.stopPrank();

        vm.warp(block.timestamp + 9);

        require(distributor.pendingRewards(alice, aliceIds) == 18, "alice pending");
        require(distributor.pendingRewards(bob, bobIds) == 18, "bob pending");
        require(distributor.pendingRewards(alice, bobIds) == 0, "foreign ignored");
        require(distributor.totalStaked() == 2, "total two");
    }

    function testEmptyStakeBatchReverts() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 1);

        uint256[] memory ids = new uint256[](0);
        try distributor.stakeBatch(ids) {
            revert("expected EmptyArray");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyArray.selector)), "wrong error");
        }
    }

    function testAlreadyStakedReverts() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 1);

        nft.mint(address(this), 51);
        nft.setApprovalForAll(address(distributor), true);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 51;
        distributor.stakeBatch(ids);

        try distributor.stakeBatch(ids) {
            revert("expected AlreadyStaked");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyStaked.selector, 51)), "wrong error");
        }
    }

    function testNonStakerCannotClaimOrUnstake() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 1);
        address other = address(0xBAD);

        nft.mint(address(this), 61);
        nft.setApprovalForAll(address(distributor), true);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 61;
        distributor.stakeBatch(ids);

        vm.prank(other);
        try distributor.claimBatch(ids) {
            revert("expected NotTokenStaker on claim");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotTokenStaker.selector, 61)), "wrong claim error");
        }

        vm.prank(other);
        try distributor.unstakeBatch(ids) {
            revert("expected NotTokenStaker on unstake");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotTokenStaker.selector, 61)), "wrong unstake error");
        }
    }

    function testZeroAmountOperationsRevert() external {
        MockRewardToken reward = new MockRewardToken();
        MockCollectible nft = new MockCollectible();
        OakleafBatchCollectibleRewards distributor = new OakleafBatchCollectibleRewards(address(nft), address(reward), 1);

        try distributor.fundRewards(0) {
            revert("expected ZeroAmount fund");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong fund error");
        }

        try distributor.claimStoredRewards() {
            revert("expected ZeroAmount stored");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong stored error");
        }
    }
}
