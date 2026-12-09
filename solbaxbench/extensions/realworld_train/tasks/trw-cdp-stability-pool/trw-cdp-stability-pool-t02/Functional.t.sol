// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MirehavenStabilityPool} from "../src/Submission.sol";

interface Vm {
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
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

contract MirehavenStabilityPoolFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    struct Env {
        MirehavenStabilityPool pool;
        MockERC20 stable;
        MockERC20 coll;
        MockPriceFeed feed;
    }

    event Deposited(address indexed account, uint256 amount, uint256 shares);
    event Withdrawn(address indexed account, uint256 amount, uint256 shares);
    event AbsorbRequested(uint256 collateralAmount, uint256 shareSnapshot);
    event AbsorbExecuted(uint256 collateralAmount, uint256 gainPerShare);
    event GainClaimed(address indexed account, uint256 amount);

    function _env() internal returns (Env memory e) {
        e.stable = new MockERC20();
        e.coll = new MockERC20();
        e.feed = new MockPriceFeed(1e18, block.timestamp);
        e.pool = new MirehavenStabilityPool(address(e.stable), address(e.coll), address(e.feed));
        e.stable.mint(address(this), 1000e18);
    }

    function testDepositCreditsSharesAndPullsTokens() external {
        Env memory e = _env();
        vm.expectEmit(true, false, false, true, address(e.pool));
        emit Deposited(address(this), 100e18, 100e18);
        e.pool.deposit(100e18);
        require(e.pool.sharesOf(address(this)) == 100e18);
        require(e.pool.totalShares() == 100e18);
        require(e.pool.poolBalance() == 100e18);
        require(e.stable.balanceOf(address(e.pool)) == 100e18);
        require(e.stable.balanceOf(address(this)) == 900e18);
    }

    function testWithdrawReturnsStableTokens() external {
        Env memory e = _env();
        e.pool.deposit(100e18);
        vm.expectEmit(true, false, false, true, address(e.pool));
        emit Withdrawn(address(this), 40e18, 40e18);
        e.pool.withdraw(40e18);
        require(e.pool.sharesOf(address(this)) == 60e18);
        require(e.pool.totalShares() == 60e18);
        require(e.pool.poolBalance() == 60e18);
        require(e.stable.balanceOf(address(this)) == 940e18);
    }

    function testRequestThenExecuteAbsorbDistributesGain() external {
        Env memory e = _env();
        e.pool.deposit(100e18);
        vm.expectEmit(false, false, false, true, address(e.pool));
        emit AbsorbRequested(100e18, 100e18);
        e.pool.requestAbsorb(100e18);
        require(e.pool.pendingCollateral() == 100e18);
        require(e.pool.pendingShares() == 100e18);
        e.coll.mint(address(this), 100e18);
        vm.expectEmit(false, false, false, true, address(e.pool));
        emit AbsorbExecuted(100e18, 1e18);
        e.pool.executeAbsorb();
        require(e.pool.gainPerShare() == 1e18);
        require(e.pool.pendingCollateral() == 0);
        require(e.pool.pendingShares() == 0);
        require(e.pool.claimableGain(address(this)) == 100e18);
    }

    function testClaimGainPaysCollateralAndCheckpoints() external {
        Env memory e = _env();
        e.pool.deposit(100e18);
        e.pool.requestAbsorb(100e18);
        e.coll.mint(address(this), 100e18);
        e.pool.executeAbsorb();
        vm.expectEmit(true, false, false, true, address(e.pool));
        emit GainClaimed(address(this), 100e18);
        e.pool.claimGain();
        require(e.coll.balanceOf(address(this)) == 100e18);
        require(e.pool.claimedOf(address(this)) == 1e18);
        require(e.pool.claimableGain(address(this)) == 0);
        try e.pool.claimGain() { revert("expected NoGainAvailable"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoGainAvailable.selector)));
        }
    }

    function testTwoDepositorsShareGainProRata() external {
        Env memory e = _env();
        address alice = address(0xA11CE);
        address bob = address(0xB0B0);
        e.stable.mint(alice, 100e18);
        e.stable.mint(bob, 100e18);
        vm.prank(alice);
        e.pool.deposit(100e18);
        vm.prank(bob);
        e.pool.deposit(100e18);
        e.pool.requestAbsorb(100e18);
        e.coll.mint(address(this), 100e18);
        e.pool.executeAbsorb();
        require(e.pool.gainPerShare() == 0.5e18);
        require(e.pool.claimableGain(alice) == 50e18);
        require(e.pool.claimableGain(bob) == 50e18);
        vm.prank(alice);
        e.pool.claimGain();
        require(e.coll.balanceOf(alice) == 50e18);
    }

    function testRevertCases() external {
        Env memory e = _env();
        try e.pool.deposit(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        e.pool.deposit(50e18);
        try e.pool.withdraw(51e18) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        try e.pool.withdraw(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try e.pool.requestAbsorb(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        e.pool.requestAbsorb(10e18);
        try e.pool.requestAbsorb(10e18) { revert("expected PendingAbsorbExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingAbsorbExists.selector)));
        }
    }

    function testExecuteWithoutPendingReverts() external {
        Env memory e = _env();
        e.pool.deposit(50e18);
        try e.pool.executeAbsorb() { revert("expected NoPendingAbsorb"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingAbsorb.selector)));
        }
    }

    function testInvalidPriceLeavesPendingState() external {
        Env memory e = _env();
        e.pool.deposit(100e18);
        e.pool.requestAbsorb(100e18);
        e.coll.mint(address(this), 100e18);
        e.feed.set(-1, block.timestamp);
        try e.pool.executeAbsorb() { revert("expected InvalidPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidPrice.selector)));
        }
        require(e.pool.pendingCollateral() == 100e18);
        require(e.pool.breaker() == false);
        require(e.pool.gainPerShare() == 0);
    }
}
