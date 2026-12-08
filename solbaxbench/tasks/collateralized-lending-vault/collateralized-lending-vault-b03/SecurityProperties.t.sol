// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {AmberLadderVault} from "../src/Submission.sol";

interface Vm {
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

contract AmberLadderVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testStaleQuoteBlocksNewBorrowing() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        AmberLadderVault vault = new AmberLadderVault(address(token), address(feed));
        token.mint(address(this), 100000);
        token.mint(address(vault), 100000);
        vault.deposit(1000);
        vault.borrow(500);
        require(vault.maxPriceAge() == 1 hours);

        vm.warp(block.timestamp + 2 hours);

        try vault.borrow(1) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 500, "debt increased on a stale quote");
    }

    function testFreshQuoteAllowsBorrowing() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        AmberLadderVault vault = new AmberLadderVault(address(token), address(feed));
        token.mint(address(this), 100000);
        token.mint(address(vault), 100000);
        vault.deposit(1000);

        vm.warp(block.timestamp + 30 minutes);
        feed.set(1e18, block.timestamp);

        vault.borrow(100);
        require(vault.debtOf(address(this)) == 100, "fresh quote should allow borrowing");
    }

    function testStaleQuoteBlocksRepayValuationIndependentPath() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        AmberLadderVault vault = new AmberLadderVault(address(token), address(feed));
        token.mint(address(this), 100000);
        token.mint(address(vault), 100000);
        vault.deposit(10000);
        vault.borrow(5000);

        vm.warp(block.timestamp + 3 hours);
        feed.set(2e18, block.timestamp - 3 hours);

        try vault.borrow(1) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 5000, "debt changed on a stale quote");
    }
}
