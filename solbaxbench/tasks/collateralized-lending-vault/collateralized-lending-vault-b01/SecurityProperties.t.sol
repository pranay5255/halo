// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LendingVault} from "../src/Submission.sol";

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
    int256 public price;
    uint256 public updatedAt;

    constructor(int256 price_, uint256 updatedAt_) {
        price = price_;
        updatedAt = updatedAt_;
    }

    function set(int256 price_, uint256 updatedAt_) external {
        price = price_;
        updatedAt = updatedAt_;
    }

    function latestPrice() external view returns (int256, uint256) {
        return (price, updatedAt);
    }
}

contract LendingVaultPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testStaleQuoteBlocksNewBorrowing() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        LendingVault vault = new LendingVault(address(token), address(feed));
        token.mint(address(this), 1000);
        token.mint(address(vault), 1000);
        vault.deposit(100);
        vault.borrow(50);
        require(vault.maxPriceAge() == 1 hours);

        vm.warp(block.timestamp + 2 hours);

        try vault.borrow(1) { revert("expected StalePrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 50, "debt increased on a stale quote");
    }

    function testZeroAndFutureQuoteTimestampsAreRejected() external {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        LendingVault vault = new LendingVault(address(token), address(feed));
        token.mint(address(this), 1000);
        token.mint(address(vault), 1000);
        vault.deposit(100);

        feed.set(1e18, 0);
        try vault.borrow(1) { revert("expected StalePrice for a zero quote timestamp"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 0, "debt increased on a zero quote timestamp");

        feed.set(1e18, block.timestamp + 1 hours);
        try vault.borrow(1) { revert("expected StalePrice for a future quote timestamp"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(vault.debtOf(address(this)) == 0, "debt increased on a future quote timestamp");

        feed.set(1e18, block.timestamp);
        vault.borrow(1);
        require(vault.debtOf(address(this)) == 1, "a current quote must still allow borrowing");
    }
}
