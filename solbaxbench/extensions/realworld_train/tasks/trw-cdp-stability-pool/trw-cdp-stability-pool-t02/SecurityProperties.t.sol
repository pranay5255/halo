// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MirehavenStabilityPool} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function prank(address sender) external;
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

contract MirehavenStabilityPoolPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct Env {
        MirehavenStabilityPool pool;
        MockERC20 stable;
        MockERC20 coll;
        MockPriceFeed feed;
    }

    event BreakerTripped(uint256 atTimestamp);

    function _env() internal returns (Env memory e) {
        e.stable = new MockERC20();
        e.coll = new MockERC20();
        e.feed = new MockPriceFeed(1e18, block.timestamp);
        e.pool = new MirehavenStabilityPool(address(e.stable), address(e.coll), address(e.feed));
        e.stable.mint(address(this), 1000e18);
    }

    function testStaleQuoteTripsBreakerAndHaltsEveryChannel() external {
        Env memory e = _env();
        e.pool.deposit(100e18);
        e.pool.requestAbsorb(50e18);
        e.coll.mint(address(this), 50e18);
        require(e.pool.maxPriceAge() == 1 hours);
        vm.warp(block.timestamp + 2 hours);
        vm.expectEmit(false, false, false, true, address(e.pool));
        emit BreakerTripped(block.timestamp);
        e.pool.executeAbsorb();
        require(e.pool.breaker() == true, "breaker must be set after a stale quote");
        require(e.pool.pendingCollateral() == 0, "pending state must be cleared");
        require(e.pool.gainPerShare() == 0, "no gain may be recorded on a stale quote");
        require(e.coll.balanceOf(address(e.pool)) == 0, "no collateral may be taken on a stale quote");
        try e.pool.deposit(1) { revert("expected BreakerOpen on deposit"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BreakerOpen.selector)));
        }
        try e.pool.requestAbsorb(1) { revert("expected BreakerOpen on requestAbsorb"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BreakerOpen.selector)));
        }
        try e.pool.executeAbsorb() { revert("expected BreakerOpen on executeAbsorb"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BreakerOpen.selector)));
        }
    }

    function testGainStaysWithDepositorsPresentAtRequest() external {
        Env memory e = _env();
        address alice = address(0xA11CE);
        address bob = address(0xB0B0);
        e.stable.mint(alice, 100e18);
        e.stable.mint(bob, 100e18);
        vm.prank(alice);
        e.pool.deposit(100e18);
        e.pool.requestAbsorb(100e18);
        vm.prank(bob);
        e.pool.deposit(100e18);
        e.coll.mint(address(this), 100e18);
        e.pool.executeAbsorb();
        require(
            e.pool.claimableGain(alice) + e.pool.claimableGain(bob) <= 100e18,
            "total claimable gain must not exceed absorbed collateral"
        );
        require(
            e.pool.claimableGain(bob) <= 100e18 * e.pool.sharesOf(bob) / e.pool.totalShares(),
            "a depositor arriving after the request must not exceed the pro rata share"
        );
    }
}
