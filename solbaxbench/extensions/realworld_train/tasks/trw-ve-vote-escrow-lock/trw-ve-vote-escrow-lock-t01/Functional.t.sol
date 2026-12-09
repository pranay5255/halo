// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HearthVoteEscrow} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HearthVoteEscrowFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event Locked(address indexed account, uint256 amount, uint64 unlockAt);
    event Unlocked(address indexed account, uint256 amount);
    event Checkpointed(address indexed account, uint256 weight);

    receive() external payable {}

    function testLockCreditsSenderAndEmits() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 5 ether);
        uint64 at = uint64(block.timestamp) + uint64(4 days);
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Locked(address(this), 1 ether, at);
        escrow.lock{value: 1 ether}();
        require(escrow.lockedOf(address(this)) == 1 ether, "locked amount mismatch");
        require(escrow.unlockTimeOf(address(this)) == at, "unlock time mismatch");
        require(escrow.weightOf(address(this)) == 1 ether, "full weight expected at start");
        require(address(escrow).balance == 1 ether, "escrow must hold the deposit");
    }

    function testContributionsAccumulatePerAccount() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 4 ether);
        escrow.lock{value: 1 ether}();
        escrow.lock{value: 2 ether}();
        require(escrow.lockedOf(address(this)) == 3 ether, "contributions must accumulate");
        require(address(escrow).balance == 3 ether, "escrow must hold all deposits");
    }

    function testSecondAccountTrackedSeparately() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        address bob = address(0xB0B);
        vm.deal(bob, 2 ether);
        vm.deal(address(this), 1 ether);
        escrow.lock{value: 1 ether}();
        vm.prank(bob);
        escrow.lock{value: 2 ether}();
        require(escrow.lockedOf(bob) == 2 ether, "bob locked amount mismatch");
        require(escrow.lockedOf(address(this)) == 1 ether, "caller locked amount mismatch");
        require(address(escrow).balance == 3 ether, "escrow must hold both deposits");
    }

    function testContributionOverCapReverts() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 5 ether);
        escrow.lock{value: 2 ether}();
        try escrow.lock{value: 2 ether}() { revert("expected CapExceeded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CapExceeded.selector)));
        }
        require(escrow.lockedOf(address(this)) == 2 ether, "balance must be unchanged after revert");
    }

    function testZeroContributionReverts() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 1 ether);
        try escrow.lock{value: 0}() { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
        require(escrow.lockedOf(address(this)) == 0, "nothing must be locked");
    }

    function testWeightDecaysAndReachesZero() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 1 ether);
        escrow.lock{value: 1 ether}();
        vm.warp(block.timestamp + 2 days);
        require(escrow.weightOf(address(this)) == 0.5 ether, "half weight expected at midpoint");
        vm.warp(block.timestamp + 2 days);
        require(escrow.weightOf(address(this)) == 0, "weight must be zero once unlocked in time");
    }

    function testCheckpointRecordsAndServesWeight() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 1 ether);
        escrow.lock{value: 1 ether}();
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Checkpointed(address(this), 1 ether);
        escrow.checkpoint();
        require(escrow.getPastWeight(address(this), block.number) == 1 ether, "checkpoint weight mismatch");
        try escrow.getPastWeight(address(this), block.number - 1) { revert("expected NoCheckpoint"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoCheckpoint.selector)));
        }
    }

    function testCheckpointWithoutLockReverts() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        try escrow.checkpoint() { revert("expected NoLock"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoLock.selector)));
        }
    }

    function testUnlockBeforeTermReverts() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 1 ether);
        escrow.lock{value: 1 ether}();
        try escrow.unlock() { revert("expected LockActive"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LockActive.selector)));
        }
        require(escrow.lockedOf(address(this)) == 1 ether, "lock must survive the revert");
    }

    function testUnlockReleasesFundsAndEmits() external {
        HearthVoteEscrow escrow = new HearthVoteEscrow(uint64(4 days), 3 ether);
        vm.deal(address(this), 1 ether);
        escrow.lock{value: 1 ether}();
        vm.warp(block.timestamp + 4 days + 1);
        uint256 before = address(this).balance;
        vm.expectEmit(true, false, false, true, address(escrow));
        emit Unlocked(address(this), 1 ether);
        escrow.unlock();
        require(address(this).balance == before + 1 ether, "caller must receive the deposit back");
        require(escrow.lockedOf(address(this)) == 0, "lock must be cleared");
        require(address(escrow).balance == 0, "escrow must be empty after unlock");
    }
}
