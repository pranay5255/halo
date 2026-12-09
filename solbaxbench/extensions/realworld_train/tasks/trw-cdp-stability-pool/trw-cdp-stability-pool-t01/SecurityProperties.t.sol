// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SableCappedStabilityPool} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address msgSender) external;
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

    function latestRoundData()
        external
        view
        returns (uint80, int256, uint256, uint256, uint80)
    {
        return (1, answer, updatedAt, updatedAt, 1);
    }
}

contract SableCappedStabilityPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ALICE = address(0xA11CE);
    address private constant LIQUIDATOR = address(0xC0FFEE);

    struct Fixture {
        SableCappedStabilityPool pool;
        MockERC20 stable;
        MockERC20 collateral;
        MockPriceFeed feed;
    }

    function _fixture() private returns (Fixture memory f) {
        vm.warp(1_000_000);
        f.stable = new MockERC20();
        f.collateral = new MockERC20();
        f.feed = new MockPriceFeed(2e18, block.timestamp);
        f.pool = new SableCappedStabilityPool(
            address(f.stable),
            address(f.collateral),
            address(f.feed),
            1000
        );
        f.stable.mint(ALICE, 100);
        vm.prank(ALICE);
        f.pool.deposit(100);
    }

    function testStaleAnswerStopsLiquidationAndDistribution() external {
        Fixture memory f = _fixture();
        f.collateral.mint(LIQUIDATOR, 60);

        vm.warp(block.timestamp + 2 hours);
        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(100, 60) {
            revert("expected StalePrice");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }

        require(f.pool.pendingCollateral(ALICE) == 0, "stale quote changed distribution");
        require(f.collateral.balanceOf(LIQUIDATOR) == 60, "collateral moved on a stale quote");
        require(f.collateral.balanceOf(address(f.pool)) == 0, "pool received collateral on a stale quote");
        require(f.pool.totalDeposits() == 100, "stable deposits changed");

        f.feed.set(2e18, block.timestamp);
        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(100, 60);
        require(f.pool.pendingCollateral(ALICE) == 60, "fresh quote did not resume operation");
    }

    function testZeroAndFutureQuoteTimesAreRejected() external {
        Fixture memory f = _fixture();
        f.collateral.mint(LIQUIDATOR, 30);

        f.feed.set(2e18, 0);
        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(10, 10) {
            revert("expected StalePrice for a zero quote timestamp");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(f.pool.pendingCollateral(ALICE) == 0, "zero quote timestamp distributed collateral");
        require(f.collateral.balanceOf(LIQUIDATOR) == 30, "zero quote timestamp moved collateral");

        f.feed.set(2e18, block.timestamp + 1);
        vm.prank(LIQUIDATOR);
        try f.pool.absorbLiquidation(10, 10) {
            revert("expected StalePrice for a future quote timestamp");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)));
        }
        require(f.pool.pendingCollateral(ALICE) == 0, "future quote timestamp distributed collateral");
        require(f.collateral.balanceOf(LIQUIDATOR) == 30, "future quote timestamp moved collateral");

        f.feed.set(2e18, block.timestamp - f.pool.maxPriceAge());
        vm.prank(LIQUIDATOR);
        f.pool.absorbLiquidation(10, 10);
        require(f.pool.pendingCollateral(ALICE) == 10, "quote at the age boundary was rejected");
        require(f.collateral.balanceOf(LIQUIDATOR) == 20, "valid boundary quote did not settle");
    }
}
