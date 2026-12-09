// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FjordPerpEngine} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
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

contract FjordPerpEnginePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct Setup {
        FjordPerpEngine engine;
        MockERC20 token;
        MockPriceFeed feed;
    }

    function _rig() internal returns (Setup memory s) {
        MockERC20 token = new MockERC20();
        MockPriceFeed feed = new MockPriceFeed(1e18, block.timestamp);
        s.engine = new FjordPerpEngine(address(token), address(feed), 1e14);
        s.token = token;
        s.feed = feed;
        token.mint(address(this), 1000e18);
    }

    function _expectStale(bytes memory reason) private pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.StalePrice.selector)), "expected StalePrice");
    }

    function _assertUntouched(Setup memory s) private view {
        (int256 size, uint256 coll, , ) = s.engine.positionOf(address(this));
        require(size == 100e18, "position size changed on a stale quote");
        require(coll == 30e18, "collateral changed on a stale quote");
    }

    function testStaleQuoteCannotChangePositionViaLiquidation() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        vm.warp(block.timestamp + 2 hours);
        s.feed.set(0.7e18, block.timestamp - 2 hours);
        vm.prank(address(0xBEEF));
        try s.engine.liquidate(address(this)) { revert("expected StalePrice"); }
        catch (bytes memory reason) { _expectStale(reason); }
        _assertUntouched(s);
    }

    function testFutureQuoteCannotChangePositionViaLiquidation() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        s.feed.set(0.7e18, block.timestamp + 1 hours);
        vm.prank(address(0xBEEF));
        try s.engine.liquidate(address(this)) { revert("expected StalePrice"); }
        catch (bytes memory reason) { _expectStale(reason); }
        _assertUntouched(s);
    }

    function testZeroQuoteTimestampCannotChangePositionViaLiquidation() external {
        Setup memory s = _rig();
        s.engine.open(100e18, 30e18);
        s.feed.set(0.7e18, 0);
        vm.prank(address(0xBEEF));
        try s.engine.liquidate(address(this)) { revert("expected StalePrice"); }
        catch (bytes memory reason) { _expectStale(reason); }
        _assertUntouched(s);
        s.feed.set(0.7e18, block.timestamp);
        vm.prank(address(0xBEEF));
        s.engine.liquidate(address(this));
        (int256 size, , , ) = s.engine.positionOf(address(this));
        require(size == 50e18, "a current quote must still allow liquidation");
    }
}
