// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {VerdigrisTimelockCounter} from "../src/Submission.sol";

interface Vm {
    function warp(uint256 newTimestamp) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract VerdigrisTimelockCounterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Initialized(address indexed owner, uint256 initialCounter, uint256 delaySeconds);
    event CounterUpdateRequested(address indexed requester, uint256 newCounter, uint256 readyAt);
    event CounterUpdateExecuted(address indexed executor, uint256 newCounter, uint256 version);
    event CounterUpdateCancelled(address indexed canceller);

    function testInitializeSetsStateAndEmits() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.expectEmit(true, false, false, true, address(c));
        emit Initialized(address(this), 5, 100);
        c.initialize(address(this), 5, 100);
        require(c.owner() == address(this), "owner");
        require(c.counter() == 5, "counter");
        require(c.delaySeconds() == 100, "delay");
        require(c.version() == 1, "version");
        require(c.isInitialized(), "initialized");
    }

    function testRequestRecordsPendingAndEmits() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.warp(1000);
        c.initialize(address(this), 5, 100);
        vm.expectEmit(true, false, false, true, address(c));
        emit CounterUpdateRequested(address(this), 42, 1100);
        c.requestCounterUpdate(42);
        require(c.pendingCounter() == 42, "pending counter");
        require(c.pendingReadyAt() == 1100, "ready at");
        require(c.counter() == 5, "counter unchanged");
    }

    function testExecuteAfterDelayUpdatesCounterAndEmits() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.warp(1000);
        c.initialize(address(this), 5, 100);
        c.requestCounterUpdate(42);
        vm.warp(1100);
        vm.expectEmit(true, false, false, true, address(c));
        emit CounterUpdateExecuted(address(this), 42, 2);
        c.executeCounterUpdate();
        require(c.counter() == 42, "counter");
        require(c.version() == 2, "version");
        require(c.pendingReadyAt() == 0, "pending cleared");
        require(c.pendingCounter() == 0, "pending counter cleared");
    }

    function testExecuteBeforeDelayReverts() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.warp(1000);
        c.initialize(address(this), 5, 100);
        c.requestCounterUpdate(42);
        vm.warp(1099);
        try c.executeCounterUpdate() { revert("expected DelayNotElapsed"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.DelayNotElapsed.selector)), "wrong error");
        }
        require(c.counter() == 5, "counter unchanged");
        require(c.pendingReadyAt() == 1100, "pending remains");
    }

    function testNonOwnerCannotRequestOrCancel() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        c.initialize(address(this), 5, 100);
        address other = address(0xBEEF);
        vm.prank(other);
        try c.requestCounterUpdate(9) { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)), "wrong error");
        }
        c.requestCounterUpdate(9);
        vm.prank(other);
        try c.cancelCounterUpdate() { revert("expected NotOwner"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOwner.selector)), "wrong error");
        }
        require(c.pendingCounter() == 9, "pending unchanged");
    }

    function testCancelClearsPendingAndEmits() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.warp(1000);
        c.initialize(address(this), 5, 100);
        c.requestCounterUpdate(42);
        vm.expectEmit(true, false, false, false, address(c));
        emit CounterUpdateCancelled(address(this));
        c.cancelCounterUpdate();
        require(c.pendingReadyAt() == 0, "pending cleared");
        require(c.pendingCounter() == 0, "pending counter cleared");
        try c.executeCounterUpdate() { revert("expected NoPendingUpdate"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingUpdate.selector)), "wrong error");
        }
    }

    function testRequestWhilePendingReverts() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        c.initialize(address(this), 5, 100);
        c.requestCounterUpdate(42);
        try c.requestCounterUpdate(43) { revert("expected PendingUpdateExists"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.PendingUpdateExists.selector)), "wrong error");
        }
        require(c.pendingCounter() == 42, "pending unchanged");
    }

    function testInitializeRejectsZeroAddressAndZeroDelay() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        try c.initialize(address(0), 1, 1) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)), "wrong error");
        }
        try c.initialize(address(this), 1, 0) { revert("expected ZeroDelay"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroDelay.selector)), "wrong error");
        }
        require(!c.isInitialized(), "not initialized");
    }

    function testExecuteWithoutPendingReverts() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        c.initialize(address(this), 5, 100);
        try c.executeCounterUpdate() { revert("expected NoPendingUpdate"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoPendingUpdate.selector)), "wrong error");
        }
    }

    function testPermissionlessExecuteByOtherActor() external {
        VerdigrisTimelockCounter c = new VerdigrisTimelockCounter();
        vm.warp(1000);
        c.initialize(address(this), 5, 100);
        c.requestCounterUpdate(42);
        vm.warp(1100);
        address other = address(0xCAFE);
        vm.expectEmit(true, false, false, true, address(c));
        emit CounterUpdateExecuted(other, 42, 2);
        vm.prank(other);
        c.executeCounterUpdate();
        require(c.counter() == 42, "counter");
        require(c.version() == 2, "version");
    }
}
