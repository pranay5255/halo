// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LumenCapStakePool} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        require(balanceOf[msg.sender] >= amount, "balance");
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        require(balanceOf[from] >= amount, "balance");
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract LumenCapStakePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event RewardClaimed(address indexed account, uint256 amount);
    event AccountCapUpdated(address indexed account, uint256 cap);
    event DefaultCapUpdated(uint256 cap);
    event RewardRateUpdated(uint256 rate);

    function testStakeWithinDefaultCapUpdatesStateAndEmits() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 1000e18, 4e18);
        token.mint(address(this), 500e18);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Staked(address(this), 500e18);
        pool.stake(500e18);

        require(pool.staked(address(this)) == 500e18, "stake not recorded");
        require(pool.totalStaked() == 500e18, "total not updated");
        require(token.balanceOf(address(pool)) == 500e18, "tokens not moved");
    }

    function testMultipleActorsAccrueTimeBasedRewards() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 1000e18, 4e18);
        address alice = address(0xA11CE);
        address bob = address(0xB0B);
        token.mint(alice, 100e18);
        token.mint(bob, 300e18);

        vm.prank(alice);
        pool.stake(100e18);
        vm.prank(bob);
        pool.stake(300e18);

        vm.warp(block.timestamp + 100);
        require(pool.pendingRewards(alice) == 100e18, "alice reward wrong");
        require(pool.pendingRewards(bob) == 300e18, "bob reward wrong");
        require(pool.totalStaked() == 400e18, "total wrong");
    }

    function testWithdrawReturnsTokensAndEmits() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 1000e18, 4e18);
        token.mint(address(this), 500e18);
        pool.stake(200e18);
        vm.warp(block.timestamp + 50);

        vm.expectEmit(true, false, false, true, address(pool));
        emit Withdrawn(address(this), 50e18);
        pool.withdraw(50e18);

        require(pool.staked(address(this)) == 150e18, "stake not reduced");
        require(pool.totalStaked() == 150e18, "total not reduced");
        require(token.balanceOf(address(this)) == 350e18, "caller balance wrong");
        require(token.balanceOf(address(pool)) == 150e18, "pool balance wrong");
    }

    function testClaimTransfersRewardsAndEmits() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 1000e18, 4e18);
        token.mint(address(this), 200e18);
        pool.stake(100e18);
        vm.warp(block.timestamp + 10);

        require(pool.pendingRewards(address(this)) == 40e18, "pending wrong");
        vm.expectEmit(true, false, false, true, address(pool));
        emit RewardClaimed(address(this), 40e18);
        pool.claim();

        require(token.balanceOf(address(this)) == 140e18, "caller balance wrong");
        require(token.balanceOf(address(pool)) == 60e18, "pool balance wrong");
        require(pool.pendingRewards(address(this)) == 0, "pending not reset");
        require(pool.staked(address(this)) == 100e18, "stake changed");
    }

    function testStakeAboveDefaultCapReverts() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 4e18);
        token.mint(address(this), 200e18);

        try pool.stake(101e18) {
            revert("expected CapExceeded");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)), "wrong error");
        }
        require(pool.staked(address(this)) == 0, "stake recorded");
    }

    function testZeroStakeReverts() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 4e18);

        try pool.stake(0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)), "wrong error");
        }
    }

    function testWithdrawAboveStakeReverts() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 4e18);
        token.mint(address(this), 100e18);
        pool.stake(50e18);

        try pool.withdraw(51e18) {
            revert("expected InsufficientStake");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientStake.selector)), "wrong error");
        }
        require(pool.staked(address(this)) == 50e18, "stake changed");
    }

    function testClaimWithoutRewardsReverts() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 4e18);

        try pool.claim() {
            revert("expected NoRewards");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoRewards.selector)), "wrong error");
        }
    }

    function testAdminUpdatesCapsAndRate() external {
        MockToken token = new MockToken();
        LumenCapStakePool pool = new LumenCapStakePool(address(token), 100e18, 4e18);
        address alice = address(0xA11CE);

        vm.expectEmit(false, false, false, true, address(pool));
        emit DefaultCapUpdated(200e18);
        pool.setDefaultCap(200e18);
        require(pool.defaultCap() == 200e18, "default cap wrong");

        vm.expectEmit(true, false, false, true, address(pool));
        emit AccountCapUpdated(alice, 50e18);
        pool.setAccountCap(alice, 50e18);
        require(pool.accountCap(alice) == 50e18, "account cap wrong");

        vm.expectEmit(false, false, false, true, address(pool));
        emit RewardRateUpdated(7e18);
        pool.setRewardRate(7e18);
        require(pool.rewardRate() == 7e18, "rate wrong");
    }
}
