// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {KestrelTimelockCollectibleRewards} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool checkTopic1, bool checkTopic2, bool checkTopic3, bool checkData, address emitter) external;
    function warp(uint256 timestamp) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract MockERC721 {
    mapping(uint256 => address) public ownerOf;

    function mint(address to, uint256 tokenId) external {
        ownerOf[tokenId] = to;
    }

    function transferFrom(address from, address to, uint256 tokenId) external {
        require(ownerOf[tokenId] == from, "owner");
        ownerOf[tokenId] = to;
    }
}

contract KestrelTimelockCollectibleRewardsFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed staker, uint256 indexed tokenId);
    event UnstakeRequested(address indexed staker, uint256 indexed tokenId, uint256 unlockTime);
    event UnstakeExecuted(address indexed staker, uint256 indexed tokenId, uint256 reward);
    event RewardsFunded(address indexed funder, uint256 requested, uint256 credited);

    function testStakeRecordsStakerAndMovesCollectible() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);

        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(dist));
        emit Staked(alice, 1);
        dist.stake(1);

        require(dist.stakerOf(1) == alice, "staker");
        require(dist.totalStaked() == 1, "total");
        require(nft.ownerOf(1) == address(dist), "custody");
        require(dist.accruedRewards(1) == 0, "initial rewards");
    }

    function testAccruedRewardsIncreaseWithTime() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);

        vm.warp(block.timestamp + 10);
        require(dist.accruedRewards(1) == 50, "ten seconds");
        vm.warp(block.timestamp + 10);
        require(dist.accruedRewards(1) == 100, "twenty seconds");
    }

    function testRequestUnstakeSetsUnlockAndEmits() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);

        vm.warp(block.timestamp + 10);
        uint256 expectedUnlock = block.timestamp + 100;
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(dist));
        emit UnstakeRequested(alice, 1, expectedUnlock);
        dist.requestUnstake(1);

        require(dist.unlockTime(1) == expectedUnlock, "unlock");
        require(dist.accruedRewards(1) == 50, "request accrual");
    }

    function testExecuteUnstakeAfterTimelockPaysRewardAndReturnsCollectible() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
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
        uint256 unlock = dist.unlockTime(1);
        vm.warp(unlock);

        uint256 expectedReward = 550;
        vm.prank(alice);
        vm.expectEmit(true, true, false, true, address(dist));
        emit UnstakeExecuted(alice, 1, expectedReward);
        dist.executeUnstake(1);

        require(nft.ownerOf(1) == alice, "returned");
        require(rewardToken.balanceOf(alice) == expectedReward, "reward paid");
        require(dist.rewardPool() == 450, "remaining pool");
        require(dist.totalStaked() == 0, "total cleared");
        require(dist.stakerOf(1) == address(0), "staker cleared");
        require(dist.unlockTime(1) == 0, "unlock cleared");
        require(dist.accruedRewards(1) == 0, "accrual cleared");
    }

    function testExecuteUnstakeBeforeUnlockReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);
        vm.prank(alice);
        dist.requestUnstake(1);

        vm.prank(alice);
        try dist.executeUnstake(1) {
            revert("expected TimelockActive");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.TimelockActive.selector)),
                "selector"
            );
        }
        require(dist.stakerOf(1) == alice, "still staked");
    }

    function testExecuteUnstakeWithoutRequestReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);

        vm.prank(alice);
        try dist.executeUnstake(1) {
            revert("expected NoRequest");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRequest.selector)),
                "selector"
            );
        }
    }

    function testRequestUnstakeByNonStakerReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);

        vm.prank(bob);
        try dist.requestUnstake(1) {
            revert("expected NotStaker");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotStaker.selector)),
                "selector"
            );
        }
    }

    function testStakeByNonOwnerReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        address bob = address(0xB0B0);
        nft.mint(alice, 1);

        vm.prank(bob);
        try dist.stake(1) {
            revert("expected NotOwner");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)),
                "selector"
            );
        }
    }

    function testFundRewardsZeroReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address funder = address(0xF00D);

        vm.prank(funder);
        try dist.fundRewards(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)),
                "selector"
            );
        }
    }

    function testFundRewardsIncreasesPoolAndEmits() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address funder = address(0xF00D);
        rewardToken.mint(funder, 500);

        vm.prank(funder);
        vm.expectEmit(true, false, false, true, address(dist));
        emit RewardsFunded(funder, 200, 200);
        dist.fundRewards(200);

        require(dist.rewardPool() == 200, "pool");
        require(rewardToken.balanceOf(address(dist)) == 200, "balance");
    }

    function testStakeAlreadyStakedReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);

        vm.prank(alice);
        try dist.stake(1) {
            revert("expected AlreadyStaked");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyStaked.selector)),
                "selector"
            );
        }
    }

    function testRequestTwiceReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);
        vm.prank(alice);
        dist.requestUnstake(1);

        vm.prank(alice);
        try dist.requestUnstake(1) {
            revert("expected RequestExists");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RequestExists.selector)),
                "selector"
            );
        }
    }

    function testExecuteUnstakeWithoutRewardsReverts() external {
        MockERC20 rewardToken = new MockERC20();
        MockERC721 nft = new MockERC721();
        KestrelTimelockCollectibleRewards dist = new KestrelTimelockCollectibleRewards(
            address(nft),
            address(rewardToken),
            5,
            100
        );
        address alice = address(0xA11CE0);
        nft.mint(alice, 1);
        vm.prank(alice);
        dist.stake(1);
        vm.prank(alice);
        dist.requestUnstake(1);
        vm.warp(dist.unlockTime(1));

        vm.prank(alice);
        try dist.executeUnstake(1) {
            revert("expected InsufficientRewards");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientRewards.selector)),
                "selector"
            );
        }
    }
}
