// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HazelwoodExitQueue} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HazelwoodExitQueueFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Staked(address indexed account, uint256 shares);
    event ExitRequested(uint256 indexed index, address indexed account, uint256 shares);
    event EpochSettled(uint256 rate);
    event SlashRecorded(uint256 amount);
    event ExitExecuted(uint256 indexed index, address indexed account, uint256 shares, uint256 payout);

    receive() external payable {}

    function testStakeMintsSharesAtParityAndEmits() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 2 ether);
        vm.expectEmit(true, false, false, true, address(q));
        emit Staked(address(this), 1 ether);
        q.stake{value: 1 ether}();
        require(q.sharesOf(address(this)) == 1e18);
        require(address(q).balance == 1 ether);
    }

    function testStakeAtHigherRateMintsFewerShares() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 2 ether);
        q.stake{value: 1 ether}();
        q.settleEpoch(2e18);
        q.stake{value: 1 ether}();
        require(q.sharesOf(address(this)) == 1e18 + 5e17);
        require(q.currentRate() == 2e18);
    }

    function testRequestExitQueuesAndEmits() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 2 ether);
        q.stake{value: 2 ether}();
        vm.expectEmit(true, true, false, true, address(q));
        emit ExitRequested(0, address(this), 1e18);
        q.requestExit(1e18);
        require(q.sharesOf(address(this)) == 1e18);
        require(q.pendingExitShares() == 1e18);
        require(q.queueLength() == 1);
    }

    function testExecuteExitsPaysAtEpochRateAndEmits() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 2 ether);
        q.stake{value: 2 ether}();
        q.requestExit(1e18);
        q.settleEpoch(2e18);
        vm.expectEmit(true, true, false, true, address(q));
        emit ExitExecuted(0, address(this), 1e18, 2e18);
        q.executeExits(1);
        require(q.queueLength() == 0);
        require(q.pendingExitShares() == 0);
        require(address(this).balance == 2 ether);
    }

    function testSettleEpochUpdatesRateAndRevertsOnZero() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.expectEmit(true, false, false, true, address(q));
        emit EpochSettled(15e17);
        q.settleEpoch(15e17);
        require(q.currentRate() == 15e17);
        try q.settleEpoch(0) { revert("expected RateIsZero"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.RateIsZero.selector)));
        }
    }

    function testRecordSlashTracksSlashedTotal() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 1 ether);
        q.stake{value: 1 ether}();
        vm.expectEmit(true, false, false, true, address(q));
        emit SlashRecorded(4e17);
        q.recordSlash(4e17);
        require(q.totalSlashed() == 4e17);
        try q.recordSlash(0) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        try q.recordSlash(2 ether) { revert("expected SlashExceedsPool"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.SlashExceedsPool.selector)));
        }
    }

    function testSecondActorTrackedSeparately() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        address other = address(0xBEEF);
        vm.deal(address(this), 1 ether);
        vm.deal(other, 2 ether);
        q.stake{value: 1 ether}();
        vm.prank(other);
        q.stake{value: 2 ether}();
        require(q.sharesOf(other) == 2e18);
        require(q.sharesOf(address(this)) == 1e18);
    }

    function testRequestExitReverts() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        vm.deal(address(this), 1 ether);
        q.stake{value: 1 ether}();
        try q.requestExit(0) { revert("expected ZeroShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroShares.selector)));
        }
        try q.requestExit(2e18) { revert("expected InsufficientShares"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientShares.selector)));
        }
        require(q.sharesOf(address(this)) == 1e18);
    }

    function testExecuteExitsReverts() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        try q.executeExits(0) { revert("expected ZeroEntries"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroEntries.selector)));
        }
        try q.executeExits(1) { revert("expected QueueEmpty"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.QueueEmpty.selector)));
        }
    }

    function testClaimWithNothingReverts() external {
        HazelwoodExitQueue q = new HazelwoodExitQueue();
        require(q.claimableOf(address(this)) == 0);
        try q.claim() { revert("expected NothingToClaim"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NothingToClaim.selector)));
        }
    }
}
