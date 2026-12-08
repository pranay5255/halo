// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WillowBatchStakePool} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    string public constant name = "Mock";
    string public constant symbol = "MOCK";
    uint8 public constant decimals = 18;

    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balances[msg.sender] >= amount, "balance");
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 allowed = allowances[from][msg.sender];
        require(allowed >= amount, "allowance");
        require(balances[from] >= amount, "balance");
        allowances[from][msg.sender] = allowed - amount;
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract WillowBatchStakePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event BatchStaked(address indexed account, uint256 entryCount, uint256 totalAmount);
    event RewardsClaimed(address indexed account, uint256 rewardAmount);
    event BatchExited(address indexed account, uint256 entryCount, uint256 principalAmount, uint256 rewardAmount);

    function testStakeBatchCreatesEntriesAndEmits() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 1000 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](3);
        amounts[0] = 2 ether;
        amounts[1] = 3 ether;
        amounts[2] = 5 ether;

        vm.expectEmit(true, false, false, true, address(pool));
        emit BatchStaked(address(this), 3, 10 ether);
        pool.stakeBatch(amounts);

        require(pool.entryCount(address(this)) == 3, "entry count");
        (uint256 amount0,, uint256 last0, bool active0) = pool.getEntry(address(this), 0);
        (uint256 amount1,,, bool active1) = pool.getEntry(address(this), 1);
        (uint256 amount2,,, bool active2) = pool.getEntry(address(this), 2);
        require(amount0 == 2 ether && amount1 == 3 ether && amount2 == 5 ether, "amounts");
        require(active0 && active1 && active2, "active");
        require(last0 == block.timestamp, "timestamp");
        require(token.balanceOf(address(pool)) == 10 ether, "pool token balance");
    }

    function testClaimBatchPaysAccumulatedRewardsAndUpdatesCheckpoint() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 1000 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 2 ether;
        amounts[1] = 3 ether;
        pool.stakeBatch(amounts);

        token.mint(address(pool), 100 ether);
        vm.warp(block.timestamp + 10);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 0;
        ids[1] = 1;
        uint256 expectedReward = ((2 ether * 1e16 * 10) / 1e18) + ((3 ether * 1e16 * 10) / 1e18);

        vm.expectEmit(true, false, false, true, address(pool));
        emit RewardsClaimed(address(this), expectedReward);
        pool.claimBatch(ids);

        require(token.balanceOf(address(this)) == 1000 ether - 5 ether + expectedReward, "reward paid");
        require(pool.pendingReward(address(this), 0) == 0, "entry0 reset");
        require(pool.pendingReward(address(this), 1) == 0, "entry1 reset");
    }

    function testExitBatchReturnsPrincipalAndReward() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 2e16);

        token.mint(address(this), 1000 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 4 ether;
        amounts[1] = 1 ether;
        pool.stakeBatch(amounts);

        token.mint(address(pool), 100 ether);
        vm.warp(block.timestamp + 5);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 0;
        ids[1] = 1;
        uint256 expectedReward = ((4 ether * 2e16 * 5) / 1e18) + ((1 ether * 2e16 * 5) / 1e18);

        vm.expectEmit(true, false, false, true, address(pool));
        emit BatchExited(address(this), 2, 5 ether, expectedReward);
        pool.exitBatch(ids);

        require(token.balanceOf(address(this)) == 1000 ether + expectedReward, "principal and reward returned");
        (uint256 amount0,, , bool active0) = pool.getEntry(address(this), 0);
        (uint256 amount1,, , bool active1) = pool.getEntry(address(this), 1);
        require(amount0 == 0 && amount1 == 0, "amount cleared");
        require(!active0 && !active1, "inactive");
    }

    function testMultipleActorsAreTrackedSeparately() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);
        address alice = address(0xA11CE);

        token.mint(address(this), 100 ether);
        token.mint(alice, 100 ether);
        token.approve(address(pool), type(uint256).max);
        vm.prank(alice);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory mine = new uint256[](2);
        mine[0] = 1 ether;
        mine[1] = 2 ether;
        pool.stakeBatch(mine);

        uint256[] memory hers = new uint256[](1);
        hers[0] = 7 ether;
        vm.prank(alice);
        pool.stakeBatch(hers);

        require(pool.entryCount(address(this)) == 2, "self entries");
        require(pool.entryCount(alice) == 1, "alice entries");
        (uint256 myAmount,,, bool myActive) = pool.getEntry(address(this), 1);
        (uint256 aliceAmount,,, bool aliceActive) = pool.getEntry(alice, 0);
        require(myAmount == 2 ether && myActive, "self entry");
        require(aliceAmount == 7 ether && aliceActive, "alice entry");
    }

    function testEmptyStakeBatchReverts() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        uint256[] memory amounts = new uint256[](0);
        try pool.stakeBatch(amounts) {
            revert("expected EmptyBatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.EmptyBatch.selector)), "wrong error");
        }
    }

    function testZeroAmountInStakeBatchReverts() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 100 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](2);
        amounts[0] = 1 ether;
        amounts[1] = 0;
        try pool.stakeBatch(amounts) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testClaimInvalidEntryReverts() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 100 ether);
        token.approve(address(pool), type(uint256).max);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 1 ether;
        pool.stakeBatch(amounts);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        try pool.claimBatch(ids) {
            revert("expected InvalidEntry");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidEntry.selector)), "wrong error");
        }
    }

    function testExitInactiveEntryReverts() external {
        MockToken token = new MockToken();
        WillowBatchStakePool pool = new WillowBatchStakePool(address(token), 1e16);

        token.mint(address(this), 100 ether);
        token.approve(address(pool), type(uint256).max);
        token.mint(address(pool), 100 ether);

        uint256[] memory amounts = new uint256[](1);
        amounts[0] = 2 ether;
        pool.stakeBatch(amounts);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 0;
        pool.exitBatch(ids);

        try pool.exitBatch(ids) {
            revert("expected InactiveEntry");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InactiveEntry.selector)), "wrong error");
        }
    }
}
