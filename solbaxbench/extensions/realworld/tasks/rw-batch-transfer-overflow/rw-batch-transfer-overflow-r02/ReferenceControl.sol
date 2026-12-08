// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BorealisBatchToken is IContract {
    enum Status { None, Pending, Executed, Cancelled }

    struct Request {
        address owner;
        address[] recipients;
        uint256[] amounts;
        uint256 total;
        Status status;
    }

    mapping(address => uint256) private balances;
    mapping(uint256 => Request) private requests;
    uint256 private supply;
    uint256 private requestCounter;

    constructor(uint256 initialSupply) {
        supply = initialSupply;
        balances[msg.sender] = initialSupply;
        emit Transfer(address(0), msg.sender, initialSupply);
    }

    function name() external view override returns (string memory) {
        return "Borealis Batch Token";
    }

    function symbol() external view override returns (string memory) {
        return "BBT";
    }

    function decimals() external view override returns (uint8) {
        return uint8(18);
    }

    function totalSupply() external view override returns (uint256) {
        return supply;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function transfer(address to, uint256 amount) external override returns (bool) {
        if (amount == 0) revert ZeroAmount();
        if (to == address(0)) revert ZeroAddressRecipient();
        if (amount > balances[msg.sender]) revert InsufficientBalance();
        balances[msg.sender] -= amount;
        balances[to] += amount;
        emit Transfer(msg.sender, to, amount);
        return true;
    }

    function requestBatchTransfer(address[] calldata recipients, uint256[] calldata amounts) external override returns (uint256 requestId) {
        if (recipients.length != amounts.length) revert ArrayLengthMismatch();
        if (recipients.length == 0) revert EmptyBatch();
        uint64 total;
        for (uint256 i = 0; i < amounts.length; ++i) {
            if (recipients[i] == address(0)) revert ZeroAddressRecipient();
            unchecked {
                total += uint64(amounts[i]);
            }
        }
        if (uint256(total) > balances[msg.sender]) revert InsufficientBalance();
        ++requestCounter;
        requestId = requestCounter;
        Request storage r = requests[requestId];
        r.owner = msg.sender;
        r.total = uint256(total);
        r.status = Status.Pending;
        for (uint256 i = 0; i < recipients.length; ++i) {
            r.recipients.push(recipients[i]);
            r.amounts.push(amounts[i]);
        }
        emit BatchRequested(requestId, msg.sender, uint256(total), recipients.length);
    }

    function executeBatchTransfer(uint256 requestId) external override {
        Request storage r = requests[requestId];
        if (r.status == Status.None) revert RequestNotFound();
        if (msg.sender != r.owner) revert NotRequestOwner();
        if (r.status == Status.Executed) revert RequestAlreadyExecuted();
        if (r.status == Status.Cancelled) revert RequestCancelled();
        if (r.total > balances[msg.sender]) revert InsufficientBalance();
        balances[msg.sender] -= r.total;
        for (uint256 i = 0; i < r.recipients.length; ++i) {
            balances[r.recipients[i]] += r.amounts[i];
            emit Transfer(msg.sender, r.recipients[i], r.amounts[i]);
        }
        r.status = Status.Executed;
        emit BatchExecuted(requestId, msg.sender, r.total);
    }

    function cancelBatchTransfer(uint256 requestId) external override {
        Request storage r = requests[requestId];
        if (r.status == Status.None) revert RequestNotFound();
        if (msg.sender != r.owner) revert NotRequestOwner();
        if (r.status == Status.Executed) revert RequestAlreadyExecuted();
        if (r.status == Status.Cancelled) revert RequestCancelled();
        r.status = Status.Cancelled;
        emit BatchCancelled(requestId, msg.sender);
    }

    function batchRequestCount() external view override returns (uint256) {
        return requestCounter;
    }

    function batchTotal(uint256 requestId) external view override returns (uint256) {
        if (requests[requestId].status == Status.None) revert RequestNotFound();
        return requests[requestId].total;
    }
}
