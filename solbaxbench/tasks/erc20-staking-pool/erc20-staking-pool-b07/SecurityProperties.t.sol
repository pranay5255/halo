// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AsterPriceStakePool} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 timestamp) external;
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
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

contract PropertyFeed {
    uint256 public price;
    constructor(uint256 value) { price = value; }
}

contract AsterPriceStakePoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testFractionalPriceIsAppliedBeforeDivision() external {
        vm.warp(100);
        PropertyToken stakeToken = new PropertyToken();
        PropertyToken rewardToken = new PropertyToken();
        PropertyFeed feed = new PropertyFeed(15e17);
        AsterPriceStakePool pool = new AsterPriceStakePool(address(stakeToken), address(rewardToken), address(feed));
        stakeToken.mint(address(this), 7);
        rewardToken.mint(address(pool), 100);
        pool.stake(7);
        vm.warp(103);
        require(pool.pendingUnits(address(this)) == 21);
        pool.claim();
        require(rewardToken.balanceOf(address(this)) == 31, "conversion must preserve fractional price until final division");
        require(pool.pendingUnits(address(this)) == 0);
    }

    function testSubunitPriceCanPayReward() external {
        vm.warp(100);
        PropertyToken stakeToken = new PropertyToken();
        PropertyToken rewardToken = new PropertyToken();
        PropertyFeed feed = new PropertyFeed(5e17);
        AsterPriceStakePool pool = new AsterPriceStakePool(address(stakeToken), address(rewardToken), address(feed));
        stakeToken.mint(address(this), 6);
        rewardToken.mint(address(pool), 100);
        pool.stake(6);
        vm.warp(102);
        pool.claim();
        require(rewardToken.balanceOf(address(this)) == 6, "subunit price must not be rounded to zero first");
    }
}
