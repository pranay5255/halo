// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HarrowgateDecayLedger} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HarrowgateDecayLedgerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event LockRequested(address indexed voter, uint256 amount, address indexed delegate, uint64 requestedAt);
    event LockExecuted(address indexed voter, uint256 amount, uint64 unlockTime, uint256 checkpointIndex);
    event RequestCancelled(address indexed voter, uint256 amount);
    event LockExtended(address indexed voter, uint64 oldUnlockTime, uint64 newUnlockTime, uint256 checkpointIndex);
    event DelegateChanged(address indexed voter, address indexed oldDelegate, address indexed newDelegate);
    event Withdrawn(address indexed voter, uint256 amount);

    struct LockView {
        uint256 amount;
        uint64 unlockTime;
        uint256 pendingAmount;
        uint64 requestedAt;
        address delegate;
    }

    struct CheckpointView {
        uint64 timestamp;
        uint64 unlockTime;
        uint256 weight;
    }

    receive() external payable {}

    function testRequestThenExecuteEmitsAndRecords() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x1001);
        vm.deal(voter, 5 ether);
        vm.warp(1000);

        vm.prank(voter);
        vm.expectEmit(true, true, false, true, address(ledger));
        emit LockRequested(voter, 5 ether, voter, 1000);
        ledger.requestLock{value: 5 ether}(voter);

        LockView memory current = _lock(ledger, voter);
        require(current.amount == 0);
        require(current.pendingAmount == 5 ether);
        require(current.requestedAt == 1000);
        require(current.delegate == voter);

        vm.warp(1001);
        vm.prank(voter);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit LockExecuted(voter, 5 ether, uint64(1001 + 365 days), 0);
        ledger.executeLock();

        current = _lock(ledger, voter);
        require(current.amount == 5 ether);
        require(current.unlockTime == uint64(1001 + 365 days));
        require(current.pendingAmount == 0);
        require(current.requestedAt == 0);
        require(ledger.totalWeight() == 5 ether);
        require(ledger.currentWeight(voter) == 5 ether);
        require(ledger.checkpointCount(voter) == 1);
        require(ledger.checkpointCursor(voter) == 0);
    }

    function testMultipleVotersShareOnlyTheAggregate() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address alice = address(0x2001);
        address bob = address(0x2002);
        vm.deal(alice, 2 ether);
        vm.deal(bob, 3 ether);
        vm.warp(4000);

        vm.prank(alice);
        ledger.requestLock{value: 2 ether}(alice);
        vm.prank(bob);
        ledger.requestLock{value: 3 ether}(bob);
        vm.warp(4001);
        vm.prank(alice);
        ledger.executeLock();
        vm.prank(bob);
        ledger.executeLock();

        require(ledger.currentWeight(alice) == 2 ether);
        require(ledger.currentWeight(bob) == 3 ether);
        require(ledger.totalWeight() == 5 ether);
        require(ledger.checkpointCount(alice) == 1);
        require(ledger.checkpointCount(bob) == 1);
        require(ledger.weightAt(alice, 4000) == 0);
        require(ledger.weightAt(alice, 4001) == 2 ether);
        require(ledger.weightAt(bob, 4001) == 3 ether);

        vm.warp(4001 + 1 days);
        require(ledger.currentWeight(alice) == uint256(2 ether) * 364 / 365);
        require(ledger.currentWeight(bob) == uint256(3 ether) * 364 / 365);
        require(ledger.totalWeight() == 5 ether);
    }

    function testCancelRequestReturnsPendingAmount() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x3001);
        vm.deal(voter, 2 ether);
        vm.warp(5000);
        vm.prank(voter);
        ledger.requestLock{value: 2 ether}(voter);

        vm.warp(5001);
        vm.prank(voter);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit RequestCancelled(voter, 2 ether);
        ledger.cancelRequest();

        LockView memory current = _lock(ledger, voter);
        require(current.amount == 0);
        require(current.pendingAmount == 0);
        require(current.requestedAt == 0);
        require(current.delegate == address(0));
        require(voter.balance == 2 ether);
        require(ledger.totalWeight() == 0);
        require(ledger.checkpointCount(voter) == 0);
    }

    function testExtensionAppendsThenUpdatesSameCheckpoint() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x4001);
        _openLock(ledger, voter, 2 ether, 10000);

        vm.warp(10001 + 10 days);
        vm.prank(voter);
        ledger.extendLock(5 days);
        vm.prank(voter);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit LockExtended(voter, uint64(10001 + 365 days + 5 days), uint64(10001 + 365 days + 7 days), 1);
        ledger.extendLock(2 days);

        CheckpointView memory checkpoint = _checkpoint(ledger, voter, 1);
        require(checkpoint.timestamp == uint64(10001 + 10 days));
        require(checkpoint.unlockTime == uint64(10001 + 365 days + 7 days));
        require(checkpoint.weight == 2 ether);
        require(ledger.checkpointCount(voter) == 2);
        require(ledger.checkpointCursor(voter) == 1);
        require(ledger.totalWeight() == 2 ether);
        require(ledger.weightAt(voter, 10001) == 2 ether);
        require(ledger.weightAt(voter, 10001 + 1 days) == uint256(2 ether) * 364 / 365);
        require(ledger.currentWeight(voter) == uint256(2 ether) * 362 / 365);
    }

    function testWithdrawReturnsPrincipalAndKeepsHistory() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x5001);
        _openLock(ledger, voter, 4 ether, 20000);

        vm.warp(20001 + 365 days);
        vm.prank(voter);
        vm.expectEmit(true, false, false, true, address(ledger));
        emit Withdrawn(voter, 4 ether);
        ledger.withdraw();

        LockView memory current = _lock(ledger, voter);
        require(current.amount == 0);
        require(current.unlockTime == 0);
        require(current.pendingAmount == 0);
        require(current.delegate == address(0));
        require(voter.balance == 4 ether);
        require(ledger.totalWeight() == 0);
        require(ledger.currentWeight(voter) == 0);
        require(ledger.weightAt(voter, 20001) == 4 ether);
        require(ledger.weightAt(voter, 20001 + 365 days) == 0);
        require(ledger.checkpointCount(voter) == 1);
    }

    function testDelegateChangesDoNotChangeWeight() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x7001);
        vm.deal(voter, 1 ether);
        vm.warp(6000);
        vm.prank(voter);
        ledger.requestLock{value: 1 ether}(voter);

        vm.prank(voter);
        vm.expectEmit(true, true, true, false, address(ledger));
        emit DelegateChanged(voter, voter, address(0x7002));
        ledger.setDelegate(address(0x7002));
        LockView memory current = _lock(ledger, voter);
        require(current.delegate == address(0x7002));

        vm.warp(6001);
        vm.prank(voter);
        ledger.executeLock();
        vm.prank(voter);
        vm.expectEmit(true, true, true, false, address(ledger));
        emit DelegateChanged(voter, address(0x7002), voter);
        ledger.setDelegate(voter);

        current = _lock(ledger, voter);
        require(current.delegate == voter);
        require(ledger.currentWeight(voter) == 1 ether);
        require(ledger.totalWeight() == 1 ether);
    }

    function testZeroRequestInputsRevertWithExpectedErrors() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        vm.deal(address(this), 1 ether);

        try ledger.requestLock{value: 0}(address(this)) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.ZeroAmount.selector);
        }
        try ledger.requestLock{value: 1 ether}(address(0)) {
            revert("expected ZeroDelegate");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.ZeroDelegate.selector);
        }
        require(ledger.totalWeight() == 0);
    }

    function testRequestDelayAndDuplicateRequestRevert() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x8001);
        vm.deal(voter, 2 ether);
        vm.warp(30000);
        vm.prank(voter);
        ledger.requestLock{value: 1 ether}(voter);

        vm.prank(voter);
        try ledger.executeLock() {
            revert("expected RequestNotReady");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.RequestNotReady.selector);
        }
        vm.prank(voter);
        try ledger.requestLock{value: 1 ether}(voter) {
            revert("expected RequestExists");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.RequestExists.selector);
        }

        vm.warp(30001);
        vm.prank(voter);
        ledger.executeLock();
        require(ledger.totalWeight() == 1 ether);
    }

    function testInvalidExtensionAndEarlyWithdrawRevert() external {
        HarrowgateDecayLedger ledger = new HarrowgateDecayLedger();
        address voter = address(0x9001);
        _openLock(ledger, voter, 1 ether, 40000);

        vm.prank(voter);
        try ledger.extendLock(0) {
            revert("expected InvalidExtension");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.InvalidExtension.selector);
        }
        vm.prank(voter);
        try ledger.withdraw() {
            revert("expected LockStillActive");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.LockStillActive.selector);
        }
        try ledger.weightAt(voter, block.timestamp + 1) {
            revert("expected FutureTimestamp");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.FutureTimestamp.selector);
        }
        try ledger.getCheckpoint(voter, 1) {
            revert("expected InvalidCheckpointIndex");
        } catch (bytes memory reason) {
            _requireSelector(reason, IContract.InvalidCheckpointIndex.selector);
        }
    }

    function _openLock(HarrowgateDecayLedger ledger, address voter, uint256 amount, uint256 requestTime) private {
        vm.deal(voter, amount);
        vm.warp(requestTime);
        vm.prank(voter);
        ledger.requestLock{value: amount}(voter);
        vm.warp(requestTime + 1);
        vm.prank(voter);
        ledger.executeLock();
    }

    function _lock(HarrowgateDecayLedger ledger, address voter) private view returns (LockView memory result) {
        (result.amount, result.unlockTime, result.pendingAmount, result.requestedAt, result.delegate) = ledger.getLock(voter);
    }

    function _checkpoint(HarrowgateDecayLedger ledger, address voter, uint256 index) private view returns (CheckpointView memory result) {
        (result.timestamp, result.unlockTime, result.weight) = ledger.getCheckpoint(voter, index);
    }

    function _requireSelector(bytes memory reason, bytes4 selector) private pure {
        require(keccak256(reason) == keccak256(abi.encodeWithSelector(selector)));
    }
}
