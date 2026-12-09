// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {HollowpineVoteLock} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract HollowpineVoteLockFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant ADMIN = address(0xA11CE);
    uint256 private constant NET_ONE_ETH = 997e15; // 1 ether minus the 30 bp mid-tier fee

    event Locked(address indexed voter, uint256 amount, uint256 fee, uint256 end);
    event Checkpointed(address indexed voter, uint64 blockNumber, uint96 weight);
    event Delegated(address indexed voter, address indexed representative, uint256 weight);
    event Withdrawn(address indexed voter, uint256 amount);
    event FeesSwept(address indexed admin, uint256 amount);

    function deploy() private returns (HollowpineVoteLock) {
        return new HollowpineVoteLock(ADMIN, 100, 12);
    }

    function lockAs(HollowpineVoteLock c, address voter, uint64 periods, uint256 amount) private {
        vm.deal(voter, amount);
        vm.prank(voter);
        c.lock{value: amount}(periods);
    }

    function testLockChargesMidTierFeeAndEmits() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.warp(1000);
        vm.deal(voter, 5 ether);
        vm.expectEmit(true, true, true, true, address(c));
        emit Locked(voter, 5 ether, 15e15, 1300);
        vm.prank(voter);
        c.lock{value: 5 ether}(3);
        (uint256 amount, uint64 start, uint64 end) = c.lockOf(voter);
        require(amount == 4985e15, "principal must be net of the 30 bp fee");
        require(start == 1000 && end == 1300, "term must span periods * periodLength");
        require(c.feesCollected() == 15e15, "fee must be retained");
        require(c.totalWeight() == c.currentWeight(voter), "total must mirror the new lock");
    }

    function testFeeScheduleTiers() external {
        HollowpineVoteLock c = deploy();
        require(c.feeFor(0.5 ether) == 3e15, "small tier must charge 60 bp");
        require(c.feeFor(1 ether) == 3e15, "1 ether must fall in the 30 bp tier");
        require(c.feeFor(5 ether) == 15e15, "mid tier must charge 30 bp");
        require(c.feeFor(10 ether) == 12e15, "10 ether must fall in the 12 bp tier");
        require(c.feeFor(20 ether) == 24e15, "large tier must charge 12 bp");
    }

    function testWeightDecaysLinearlyAtPeriodBoundaries() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.warp(1000);
        lockAs(c, voter, 4, 1 ether);
        require(c.currentWeight(voter) == NET_ONE_ETH, "weight must start at the principal");
        vm.warp(1100);
        require(c.currentWeight(voter) == 747750000000000000, "one period elapsed must leave 3/4");
        vm.warp(1400);
        require(c.currentWeight(voter) == 0, "weight must be zero at term end");
    }

    function testCheckpointRecordsWeightAndEmits() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.warp(1000);
        lockAs(c, voter, 4, 1 ether);
        vm.expectEmit(true, true, true, true, address(c));
        emit Checkpointed(voter, uint64(block.number), uint96(NET_ONE_ETH));
        vm.prank(voter);
        c.checkpoint();
        (uint64 blk, uint96 weight) = c.getCheckpoint(voter, 0);
        require(blk == block.number && weight == NET_ONE_ETH, "checkpoint must store block and weight");
        require(c.checkpointsLength(voter) == 1, "one checkpoint must be recorded");
    }

    function testDelegateAccumulatesAndRedelegates() external {
        HollowpineVoteLock c = deploy();
        address alice = address(0xB1);
        address bob = address(0xB2);
        address rep1 = address(0xD1);
        address rep2 = address(0xD2);
        vm.warp(1000);
        lockAs(c, alice, 4, 1 ether);
        lockAs(c, bob, 4, 1 ether);
        vm.expectEmit(true, true, true, true, address(c));
        emit Delegated(alice, rep1, NET_ONE_ETH);
        vm.prank(alice);
        c.delegate(rep1);
        vm.prank(bob);
        c.delegate(rep1);
        require(c.delegateWeight(rep1) == 2 * NET_ONE_ETH, "representative must hold both weights");
        vm.prank(alice);
        c.delegate(rep2);
        require(c.delegateWeight(rep1) == NET_ONE_ETH, "previous representative must lose the moved weight");
        require(c.delegateWeight(rep2) == NET_ONE_ETH, "new representative must gain the moved weight");
        require(c.delegateOf(alice) == rep2, "delegate map must track the newest representative");
    }

    function testWithdrawAfterTermReturnsPrincipal() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.warp(1000);
        lockAs(c, voter, 4, 1 ether);
        vm.warp(1400);
        vm.expectEmit(true, true, true, true, address(c));
        emit Withdrawn(voter, NET_ONE_ETH);
        vm.prank(voter);
        c.withdraw();
        require(voter.balance == NET_ONE_ETH, "principal must be returned net of fee");
        require(c.totalWeight() == 0, "withdrawal must release the lock's weight");
        (uint256 amount,,) = c.lockOf(voter);
        require(amount == 0, "lock must be cleared");
        require(c.feesCollected() == 3e15, "fee must stay retained");
    }

    function testSweepFeesIsAdminOnly() external {
        HollowpineVoteLock c = deploy();
        vm.warp(1000);
        lockAs(c, address(0xB1), 4, 1 ether);
        lockAs(c, address(0xB2), 4, 1 ether);
        vm.expectEmit(true, true, true, true, address(c));
        emit FeesSwept(ADMIN, 6e15);
        vm.prank(ADMIN);
        c.sweepFees();
        require(ADMIN.balance == 6e15, "admin must receive all retained fees");
        require(c.feesCollected() == 0, "fee counter must reset");
        vm.prank(address(0xB3));
        try c.sweepFees() { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NotAdmin.selector, "wrong error for non-admin sweep");
        }
        vm.prank(ADMIN);
        try c.sweepFees() { revert("expected NoFees"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NoFees.selector, "wrong error for empty sweep");
        }
    }

    function testLockRevertPaths() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.deal(voter, 3 ether);
        vm.prank(voter);
        try c.lock{value: 0}(2) { revert("expected ZeroAmount"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.ZeroAmount.selector, "wrong error for empty lock");
        }
        vm.prank(voter);
        try c.lock{value: 1 ether}(0) { revert("expected BadPeriods"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.BadPeriods.selector, "wrong error for zero periods");
        }
        vm.prank(voter);
        try c.lock{value: 1 ether}(13) { revert("expected BadPeriods"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.BadPeriods.selector, "wrong error for excess periods");
        }
        vm.prank(voter);
        c.lock{value: 1 ether}(2);
        vm.prank(voter);
        try c.lock{value: 1 ether}(2) { revert("expected AlreadyLocked"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.AlreadyLocked.selector, "wrong error for second lock");
        }
    }

    function testLifecycleRevertPaths() external {
        HollowpineVoteLock c = deploy();
        address voter = address(0xB1);
        vm.prank(voter);
        try c.withdraw() { revert("expected NothingToWithdraw"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.NothingToWithdraw.selector, "wrong error for no lock");
        }
        vm.prank(voter);
        try c.delegate(address(0xD1)) { revert("expected ZeroWeight"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.ZeroWeight.selector, "wrong error for weightless delegate");
        }
        vm.warp(1000);
        lockAs(c, voter, 4, 1 ether);
        vm.prank(voter);
        try c.delegate(address(0)) { revert("expected BadRepresentative"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.BadRepresentative.selector, "wrong error for zero representative");
        }
        vm.prank(voter);
        try c.withdraw() { revert("expected StillLocked"); }
        catch (bytes memory reason) {
            require(bytes4(reason) == IContract.StillLocked.selector, "wrong error for early withdrawal");
        }
    }
}
