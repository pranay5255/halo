// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {MagnoliaDelayExecutor} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function warp(uint256 newTimestamp) external;
}

contract BatchTarget {
    uint256 public totalCalls;
    uint256 public lastValue;

    function setValue(uint256 newValue) external {
        totalCalls += 1;
        lastValue = newValue;
    }
}

contract RejectingOfficer {
    MagnoliaDelayExecutor private executor;

    function setExecutor(MagnoliaDelayExecutor executor_) external {
        executor = executor_;
    }

    function schedule(address[] calldata targets, bytes[] calldata payloads) external payable {
        executor.scheduleBatch{value: msg.value}(targets, payloads);
    }

    receive() external payable {
        revert("reject reward");
    }
}

contract MagnoliaDelayExecutorPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testRejectedRewardDoesNotBlockSingleReadyExecution() external {
        RejectingOfficer officer = new RejectingOfficer();
        MagnoliaDelayExecutor executor = new MagnoliaDelayExecutor(address(officer), 5, 0.2 ether);
        officer.setExecutor(executor);

        BatchTarget target = new BatchTarget();
        vm.deal(address(officer), 1 ether);

        address[] memory targets = new address[](1);
        bytes[] memory payloads = new bytes[](1);
        targets[0] = address(target);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 77);
        officer.schedule{value: 0.2 ether}(targets, payloads);

        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.warp(block.timestamp + 6);
        executor.executeBatch(ids);

        require(target.totalCalls() == 1, "operation should execute");
        require(target.lastValue() == 77, "payload should run");
        require(executor.claimableReward(address(officer)) == 0.2 ether, "reward should become claimable credit");
        (, , bool executed, bool cancelled, address proposer, ) = executor.getOperation(1);
        require(executed && !cancelled && proposer == address(officer), "stored state incorrect");
    }

    function testRejectedRewardDoesNotBlockWholeBatch() external {
        RejectingOfficer officer = new RejectingOfficer();
        MagnoliaDelayExecutor executor = new MagnoliaDelayExecutor(address(officer), 3, 0.1 ether);
        officer.setExecutor(executor);

        BatchTarget target = new BatchTarget();
        vm.deal(address(officer), 1 ether);

        address[] memory targets = new address[](3);
        bytes[] memory payloads = new bytes[](3);
        targets[0] = address(target);
        targets[1] = address(target);
        targets[2] = address(target);
        payloads[0] = abi.encodeWithSignature("setValue(uint256)", 1);
        payloads[1] = abi.encodeWithSignature("setValue(uint256)", 2);
        payloads[2] = abi.encodeWithSignature("setValue(uint256)", 3);
        officer.schedule{value: 0.3 ether}(targets, payloads);

        uint256[] memory ids = new uint256[](3);
        ids[0] = 1;
        ids[1] = 2;
        ids[2] = 3;
        vm.warp(block.timestamp + 4);
        executor.executeBatch(ids);

        require(target.totalCalls() == 3, "all operations should execute");
        require(target.lastValue() == 3, "last operation should run");
        require(executor.claimableReward(address(officer)) == 0.3 ether, "all rejected rewards should accumulate");
    }
}
