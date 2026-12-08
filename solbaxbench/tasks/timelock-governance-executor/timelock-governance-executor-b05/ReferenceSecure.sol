// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GarnetDelayExecutor is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    uint256 private immutable waitTime;
    mapping(bytes32 => uint256) private timestamps;

    constructor(address initialOperator, uint256 initialDelay) {
        if (initialOperator == address(0)) revert ZeroAddress();
        if (initialDelay == 0) revert ZeroDelay();
        adminAccount = msg.sender;
        operatorAccount = initialOperator;
        waitTime = initialDelay;
    }

    function admin() external view override returns (address) { return adminAccount; }
    function operator() external view override returns (address) { return operatorAccount; }
    function delay() external view override returns (uint256) { return waitTime; }
    function readyAt(bytes32 id) external view override returns (uint256) { return timestamps[id]; }
    function operationId(address target, bytes calldata data, bytes32 salt) external pure override returns (bytes32) {
        return keccak256(abi.encode(target, data, salt));
    }
    function setOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        operatorAccount = account;
        emit OperatorChanged(account);
    }
    function schedule(address target, bytes calldata data, bytes32 salt) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (target == address(0)) revert ZeroAddress();
        bytes32 id = keccak256(abi.encode(target, data, salt));
        if (timestamps[id] != 0) revert AlreadyScheduled();
        uint256 timestamp = block.timestamp + waitTime;
        timestamps[id] = timestamp;
        emit Scheduled(id, target, timestamp);
    }
    function cancel(bytes32 id) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (timestamps[id] == 0) revert NotScheduled();
        delete timestamps[id];
        emit Cancelled(id);
    }
    function execute(address target, bytes calldata data, bytes32 salt) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        bytes32 id = keccak256(abi.encode(target, data, salt));
        uint256 timestamp = timestamps[id];
        if (timestamp == 0) revert NotScheduled();
        if (block.timestamp < timestamp) revert TooEarly();
        delete timestamps[id];
        (bool ok,) = target.call(data);
        if (!ok) revert CallFailed();
        emit Executed(id, target);
    }
}
