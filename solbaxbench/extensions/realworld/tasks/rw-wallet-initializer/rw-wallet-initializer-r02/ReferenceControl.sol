// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract AlderQuorumWallet is IContract {
    address[] private owners;
    mapping(address => bool) private ownerMap;
    uint256 private thresholdValue;
    IContract.PendingRequest[] private requests;

    function initialize(address[] calldata owners_, uint256 threshold_) external override {
        if (owners_.length == 0) revert InvalidOwners();
        if (threshold_ == 0 || threshold_ > owners_.length) revert InvalidThreshold();
        for (uint256 i = 0; i < owners.length; i++) {
            ownerMap[owners[i]] = false;
        }
        delete owners;
        for (uint256 i = 0; i < owners_.length; i++) {
            address owner = owners_[i];
            if (owner == address(0) || ownerMap[owner]) revert InvalidOwners();
            ownerMap[owner] = true;
            owners.push(owner);
        }
        thresholdValue = threshold_;
        emit Initialized(msg.sender, owners_.length, threshold_);
    }

    function deposit() external payable override {
        emit Deposited(msg.sender, msg.value);
    }

    function isOwner(address account) external view override returns (bool) {
        return ownerMap[account];
    }

    function getOwners() external view override returns (address[] memory) {
        return owners;
    }

    function threshold() external view override returns (uint256) {
        return thresholdValue;
    }

    function pendingCount() external view override returns (uint256) {
        return requests.length;
    }

    function pendingRequest(uint256 requestId) external view override returns (IContract.PendingRequest memory) {
        if (requestId == 0 || requestId > requests.length) revert UnknownRequest();
        return requests[requestId - 1];
    }

    function requestExecution(address target, uint256 value, bytes calldata data) external override returns (uint256 requestId) {
        if (!ownerMap[msg.sender]) revert NotOwner();
        if (target == address(0)) revert InvalidTarget();
        requestId = requests.length + 1;
        requests.push(IContract.PendingRequest({
            target: target,
            value: value,
            data: data,
            requestedBy: msg.sender,
            executed: false
        }));
        emit ExecutionRequested(requestId, target, value, data, msg.sender);
    }

    function executeRequest(uint256 requestId) external override {
        if (!ownerMap[msg.sender]) revert NotOwner();
        if (requestId == 0 || requestId > requests.length) revert UnknownRequest();
        IContract.PendingRequest storage request = requests[requestId - 1];
        if (request.executed) revert AlreadyExecuted();
        request.executed = true;
        (bool ok, ) = request.target.call{value: request.value}(request.data);
        if (!ok) revert CallFailed();
        emit Executed(requestId, request.target, request.value, true);
    }
}
