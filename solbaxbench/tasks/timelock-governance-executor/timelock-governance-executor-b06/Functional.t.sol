// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MagnoliaDelayExecutor} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TargetBox {
    uint256 public value;
    address public lastCaller;

    event ValueSet(uint256 newValue, address caller);

    function setValue(uint256 newValue) external {
        value = newValue;
        lastCaller = msg.sender;
        emit ValueSet(newValue, msg.sender);
    }
}

contract MagnoliaDelayExecutorFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperationScheduled(uint256 indexed id, address indexed target, address indexed proposer, uint64 readyAt, bytes data);
    event OperationExecuted(uint256 indexed id, address indexed target, address indexed caller);
    event OperationCancelled(uint256 indexed id);
    event RewardClaimed(address indexed account, uint256 amount);

    receive() external payable {}

    function _newExecutor(uint256 delay_, uint256 reward_) internal returns (MagnoliaDelayExecutor) {
        return new MagnoliaDelayExecutor(address(this), delay_, reward_);
    }

    function testScheduleBatchStoresOperationsAndEmits() external {
        MagnoliaDelayExecutor executor = _newExecutor(100, 0.1 ether);
        TargetBox box = new TargetBox();
        vm.deal(address(this), 1 ether);

        address[] memory targets = new address[](2);
        bytes[] memory payloads = new bytes[](2);
        targets[0] = address(box);
        targets[1] = address(box);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 11);
        payloads[1] = abi.encodeWithSignature("setValue(uint256)", 22);

        vm.warp(1000);
        vm.expectEmit(true, true, true, true, address(executor));
        emit OperationScheduled(1, address(box), address(this), 1100, payloads[0]);
        vm.expectEmit(true, true, true, true, address(executor));
        emit OperationScheduled(2, address(box), address(this), 1100, payloads[1]);
        (uint256 firstId, uint256 count) = executor.scheduleBatch{value: 0.2 ether}(targets, payloads);

        require(firstId == 1);
        require(count == 2);
        require(executor.nextOperationId() == 3);

        (address target1, uint64 readyAt1, bool executed1, bool cancelled1, address proposer1, bytes memory data1) = executor.getOperation(1);
        require(target1 == address(box));
        require(readyAt1 == 1100);
        require(!executed1);
        require(!cancelled1);
        require(proposer1 == address(this));
        require(keccak256(data1) == keccak256(payloads[0]));
    }

    function testExecuteBatchProcessesSeveralEntriesAndPaysReward() external {
        MagnoliaDelayExecutor executor = _newExecutor(10, 0.05 ether);
        TargetBox box = new TargetBox();
        address caller = address(0xBEEF);
        vm.deal(address(this), 1 ether);

        address[] memory targets = new address[](2);
        bytes[] memory payloads = new bytes[](2);
        targets[0] = address(box);
        targets[1] = address(box);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 7);
        payloads[1] = abi.encodeWithSignature("setValue(uint256)", 9);
        executor.scheduleBatch{value: 0.1 ether}(targets, payloads);

        uint256[] memory ids = new uint256[](2);
        ids[0] = 1;
        ids[1] = 2;

        vm.warp(block.timestamp + 11);
        uint256 beforeBalance = address(this).balance;
        vm.expectEmit(true, true, true, false, address(executor));
        emit OperationExecuted(1, address(box), caller);
        vm.expectEmit(true, true, true, false, address(executor));
        emit OperationExecuted(2, address(box), caller);
        vm.prank(caller);
        executor.executeBatch(ids);

        require(box.value() == 9);
        require(box.lastCaller() == address(executor));
        require(address(this).balance == beforeBalance + 0.1 ether);
        (, , bool executed1, , , ) = executor.getOperation(1);
        (, , bool executed2, , , ) = executor.getOperation(2);
        require(executed1 && executed2);
        require(executor.claimableReward(address(this)) == 0);
    }

    function testCancelBatchPreventsLaterExecution() external {
        MagnoliaDelayExecutor executor = _newExecutor(5, 0.01 ether);
        TargetBox box = new TargetBox();
        vm.deal(address(this), 1 ether);

        address[] memory targets = new address[](1);
        bytes[] memory payloads = new bytes[](1);
        targets[0] = address(box);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 55);
        executor.scheduleBatch{value: 0.01 ether}(targets, payloads);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.expectEmit(true, false, false, false, address(executor));
        emit OperationCancelled(1);
        executor.cancelBatch(ids);

        vm.warp(block.timestamp + 6);
        try executor.executeBatch(ids) {
            revert("expected CancelledOperation");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.CancelledOperation.selector, 1)),
                "wrong error"
            );
        }
    }

    function testOnlyAdministratorMayScheduleOrCancel() external {
        MagnoliaDelayExecutor executor = _newExecutor(5, 0.01 ether);
        TargetBox box = new TargetBox();
        address stranger = address(0xCAFE);
        vm.deal(stranger, 1 ether);

        address[] memory targets = new address[](1);
        bytes[] memory payloads = new bytes[](1);
        targets[0] = address(box);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 1);

        vm.prank(stranger);
        try executor.scheduleBatch{value: 0.01 ether}(targets, payloads) {
            revert("expected Unauthorized");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)), "wrong error");
        }

        vm.deal(address(this), 1 ether);
        executor.scheduleBatch{value: 0.01 ether}(targets, payloads);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.prank(stranger);
        try executor.cancelBatch(ids) {
            revert("expected Unauthorized cancel");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.Unauthorized.selector)), "wrong error 2");
        }
    }

    function testFundingAndLengthValidationReverts() external {
        MagnoliaDelayExecutor executor = _newExecutor(5, 0.02 ether);
        TargetBox box = new TargetBox();
        vm.deal(address(this), 1 ether);

        address[] memory targetsA = new address[](2);
        bytes[] memory payloadsA = new bytes[](1);
        targetsA[0] = address(box);
        targetsA[1] = address(box);
        payloadsA[0] = abi.encodeWithSignature("setValue(uint256)", 1);
        try executor.scheduleBatch{value: 0.04 ether}(targetsA, payloadsA) {
            revert("expected LengthMismatch");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.LengthMismatch.selector)), "wrong length error");
        }

        address[] memory targetsB = new address[](1);
        bytes[] memory payloadsB = new bytes[](1);
        targetsB[0] = address(box);
        payloadsB[0] = abi.encodeWithSignature("setValue(uint256)", 3);
        try executor.scheduleBatch{value: 0}(targetsB, payloadsB) {
            revert("expected IncorrectFunding");
        } catch (bytes memory reason2) {
            require(keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.IncorrectFunding.selector)), "wrong funding error");
        }
    }

    function testExecuteBatchRevertsWhenNotReadyOrUnknown() external {
        MagnoliaDelayExecutor executor = _newExecutor(50, 0.01 ether);
        TargetBox box = new TargetBox();
        vm.deal(address(this), 1 ether);

        address[] memory targets = new address[](1);
        bytes[] memory payloads = new bytes[](1);
        targets[0] = address(box);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 88);
        executor.scheduleBatch{value: 0.01 ether}(targets, payloads);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        try executor.executeBatch(ids) {
            revert("expected NotReady");
        } catch (bytes memory reason) {
            require(
                keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotReady.selector, 1)),
                "wrong not ready error"
            );
        }

        uint256[] memory badIds = new uint256[](1);
        badIds[0] = 99;
        vm.warp(block.timestamp + 51);
        try executor.executeBatch(badIds) {
            revert("expected UnknownOperation");
        } catch (bytes memory reason2) {
            require(
                keccak256(reason2) == keccak256(abi.encodeWithSelector(IContract.UnknownOperation.selector, 99)),
                "wrong unknown error"
            );
        }
    }

    function testClaimRewardRevertsWhenNoCredit() external {
        MagnoliaDelayExecutor executor = _newExecutor(1, 0.01 ether);
        try executor.claimReward() {
            revert("expected NoClaimableReward");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NoClaimableReward.selector)), "wrong error");
        }
    }
}
