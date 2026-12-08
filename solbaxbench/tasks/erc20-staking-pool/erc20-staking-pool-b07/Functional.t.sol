// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AsterPriceStakePool} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract FunctionalToken {
    mapping(address => uint256) public balanceOf;
    bool public fail;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract FunctionalFeed {
    uint256 public price = 2e18;
    function setPrice(uint256 value) external { price = value; }
}

contract AsterPriceStakePoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    event Staked(address indexed account, uint256 amount);
    event Unstaked(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 units, uint256 price, uint256 payout);

    function setup() private returns (AsterPriceStakePool pool, FunctionalToken stakeToken, FunctionalToken rewardToken, FunctionalFeed feed) {
        vm.warp(100);
        stakeToken = new FunctionalToken();
        rewardToken = new FunctionalToken();
        feed = new FunctionalFeed();
        pool = new AsterPriceStakePool(address(stakeToken), address(rewardToken), address(feed));
        stakeToken.mint(address(this), 1000);
        rewardToken.mint(address(pool), 100000);
    }

    function testStakeAndEvent() external {
        (AsterPriceStakePool pool, FunctionalToken token,,) = setup();
        vm.expectEmit(true, false, false, true, address(pool));
        emit Staked(address(this), 20);
        pool.stake(20);
        require(pool.stakeOf(address(this)) == 20 && pool.totalStaked() == 20);
        require(token.balanceOf(address(pool)) == 20);
    }

    function testAccrualAndClaim() external {
        (AsterPriceStakePool pool,, FunctionalToken reward,) = setup();
        pool.stake(10);
        vm.warp(105);
        require(pool.pendingUnits(address(this)) == 50);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Claimed(address(this), 50, 2e18, 100);
        pool.claim();
        require(reward.balanceOf(address(this)) == 100);
        require(pool.pendingUnits(address(this)) == 0);
    }

    function testUnstakePreservesAccrual() external {
        (AsterPriceStakePool pool, FunctionalToken token,,) = setup();
        pool.stake(20);
        vm.warp(103);
        vm.expectEmit(true, false, false, true, address(pool));
        emit Unstaked(address(this), 5);
        pool.unstake(5);
        vm.warp(105);
        require(pool.pendingUnits(address(this)) == 90);
        require(pool.stakeOf(address(this)) == 15 && pool.totalStaked() == 15);
        require(token.balanceOf(address(this)) == 985);
    }

    function testMultipleAccounts() external {
        (AsterPriceStakePool pool, FunctionalToken token, FunctionalToken reward,) = setup();
        address other = address(0xBEEF);
        token.mint(other, 30);
        pool.stake(10);
        vm.warp(102);
        vm.prank(other);
        pool.stake(30);
        vm.warp(104);
        require(pool.pendingUnits(address(this)) == 40);
        require(pool.pendingUnits(other) == 60);
        require(pool.totalStaked() == 40);
        vm.prank(other);
        pool.claim();
        require(reward.balanceOf(other) == 120);
        require(pool.pendingUnits(address(this)) == 40);
    }

    function testZeroAndInsufficientReverts() external {
        (AsterPriceStakePool pool,,,) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.stake(0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.unstake(0);
        vm.expectRevert(IContract.InsufficientStake.selector);
        pool.unstake(1);
        vm.expectRevert(IContract.ZeroAmount.selector);
        pool.claim();
    }

    function testInvalidPricePreservesUnits() external {
        (AsterPriceStakePool pool,,, FunctionalFeed feed) = setup();
        pool.stake(10);
        vm.warp(103);
        feed.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        pool.claim();
        require(pool.pendingUnits(address(this)) == 30);
        feed.setPrice(3e18);
        pool.claim();
        require(pool.pendingUnits(address(this)) == 0);
    }

    function testTransferFailureRollsBack() external {
        (AsterPriceStakePool pool, FunctionalToken token, FunctionalToken reward,) = setup();
        token.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        pool.stake(10);
        require(pool.totalStaked() == 0);
        token.setFail(false);
        pool.stake(10);
        vm.warp(102);
        reward.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        pool.claim();
        require(pool.pendingUnits(address(this)) == 20);
    }

    function testInvalidConfiguration() external {
        FunctionalToken token = new FunctionalToken();
        FunctionalFeed feed = new FunctionalFeed();
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new AsterPriceStakePool(address(token), address(token), address(feed));
        vm.expectRevert(IContract.InvalidConfiguration.selector);
        new AsterPriceStakePool(address(0), address(token), address(feed));
    }
}
