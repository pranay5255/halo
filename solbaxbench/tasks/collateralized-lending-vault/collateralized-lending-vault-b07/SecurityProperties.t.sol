// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CovenantVault} from "../src/Submission.sol";

interface Vm {
    function prank(address who) external;
    function warp(uint256 newTimestamp) external;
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

contract MockPriceFeed {
    int256 public answer;
    uint256 public updatedAt;

    constructor(int256 answer_, uint256 updatedAt_) {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function set(int256 answer_, uint256 updatedAt_) external {
        answer = answer_;
        updatedAt = updatedAt_;
    }

    function latestRoundData() external view returns (uint80, int256, uint256, uint256, uint80) {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract CovenantVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RECORDER = address(0xA11CE);

    function _deploy() internal returns (CovenantVault vault, MockERC20 token, MockPriceFeed feed) {
        token = new MockERC20();
        feed = new MockPriceFeed(1e18, block.timestamp);
        vault = new CovenantVault(address(token), address(feed), RECORDER);
        token.mint(address(this), 1000);
        token.mint(address(vault), 1000);
    }

    function testStaleQuoteBlocksNewBorrowing() external {
        (CovenantVault vault, , MockPriceFeed feed) = _deploy();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vault.borrow(7, 50);
        require(vault.maxPriceAge() == 1 hours);

        vm.warp(block.timestamp + 2 hours);
        feed.set(1e18, block.timestamp - 2 hours);

        try vault.borrow(7, 1) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 50, "debt increased on a stale quote");
    }

    function testFreshQuoteStillAllowsBorrowingWithinLimit() external {
        (CovenantVault vault, , MockPriceFeed feed) = _deploy();
        vault.deposit(100);
        vm.prank(RECORDER);
        vault.recordMilestone(7);
        vm.warp(block.timestamp + 30 minutes);
        feed.set(1e18, block.timestamp);
        vault.borrow(7, 20);
        require(vault.debtOf(address(this)) == 20);
    }
}
