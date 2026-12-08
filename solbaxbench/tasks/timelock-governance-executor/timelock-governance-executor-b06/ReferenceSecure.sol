// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MagnoliaDelayExecutor is IContract {
    struct Operation {
        address target;
        uint64 readyAt;
        bool executed;
        bool cancelled;
        address proposer;
        bytes data;
    }

    address private immutable admin;
    uint256 private immutable delay;
    uint256 private immutable reward;
    uint256 private nextId;

    mapping(uint256 => Operation) private operations;
    mapping(address => uint256) private rewards;

    constructor(address administrator_, uint256 delaySeconds_, uint256 rewardPerOperation_) payable {
        admin = administrator_;
        delay = delaySeconds_;
        reward = rewardPerOperation_;
        nextId = 1;
    }

    function scheduleBatch(address[] calldata targets, bytes[] calldata payloads)
        external
        payable
        override
        returns (uint256 firstId, uint256 count)
    {
        if (msg.sender != admin) revert Unauthorized();
        uint256 len = targets.length;
        if (len == 0) revert ZeroEntries();
        if (len != payloads.length) revert LengthMismatch();
        if (msg.value != reward * len) revert IncorrectFunding();

        firstId = nextId;
        count = len;
        uint64 readyAt = uint64(block.timestamp + delay);

        for (uint256 i = 0; i < len; i++) {
            uint256 id = nextId;
            nextId = id + 1;
            Operation storage op = operations[id];
            op.target = targets[i];
            op.readyAt = readyAt;
            op.proposer = msg.sender;
            op.data = payloads[i];
            emit OperationScheduled(id, targets[i], msg.sender, readyAt, payloads[i]);
        }
    }

    function executeBatch(uint256[] calldata ids) external override {
        uint256 len = ids.length;
        if (len == 0) revert ZeroEntries();

        for (uint256 i = 0; i < len; i++) {
            uint256 id = ids[i];
            Operation storage op = operations[id];
            if (op.proposer == address(0)) revert UnknownOperation(id);
            if (op.cancelled) revert CancelledOperation(id);
            if (op.executed) revert AlreadyExecuted(id);
            if (block.timestamp < op.readyAt) revert NotReady(id);

            op.executed = true;
            (bool ok, ) = op.target.call(op.data);
            if (!ok) revert CallFailed(id);
            emit OperationExecuted(id, op.target, msg.sender);

            (bool rewardOk, ) = op.proposer.call{value: reward}("");
            if (!rewardOk) {
                rewards[op.proposer] += reward;
                emit RewardDeferred(op.proposer, reward);
            }
        }
    }

    function cancelBatch(uint256[] calldata ids) external override {
        if (msg.sender != admin) revert Unauthorized();
        uint256 len = ids.length;
        if (len == 0) revert ZeroEntries();

        for (uint256 i = 0; i < len; i++) {
            uint256 id = ids[i];
            Operation storage op = operations[id];
            if (op.proposer == address(0)) revert UnknownOperation(id);
            if (op.executed) revert AlreadyExecuted(id);
            if (op.cancelled) revert CancelledOperation(id);
            op.cancelled = true;
            emit OperationCancelled(id);
        }
    }

    function claimReward() external override {
        uint256 amount = rewards[msg.sender];
        if (amount == 0) revert NoClaimableReward();
        rewards[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert RewardTransferFailed();
        emit RewardClaimed(msg.sender, amount);
    }

    function administrator() external view override returns (address) {
        return admin;
    }

    function delaySeconds() external view override returns (uint256) {
        return delay;
    }

    function rewardPerOperation() external view override returns (uint256) {
        return reward;
    }

    function nextOperationId() external view override returns (uint256) {
        return nextId;
    }

    function claimableReward(address account) external view override returns (uint256) {
        return rewards[account];
    }

    function getOperation(uint256 id)
        external
        view
        override
        returns (address target, uint64 readyAt, bool executed, bool cancelled, address proposer, bytes memory data)
    {
        Operation storage op = operations[id];
        if (op.proposer == address(0)) revert UnknownOperation(id);
        return (op.target, op.readyAt, op.executed, op.cancelled, op.proposer, op.data);
    }
}
