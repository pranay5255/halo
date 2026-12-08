// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract PloverRequestSplitter is IContract {
    struct RequestData {
        uint256 amount;
        uint256 firstAmount;
        uint256 secondAmount;
        bool executed;
    }

    address private immutable firstRecipient;
    address private immutable secondRecipient;
    uint256 private immutable weight;
    uint256 private nextId = 1;
    mapping(uint256 => RequestData) private requests;
    mapping(address => uint256) private credits;

    constructor(address first, address second, uint256 firstWeight) {
        if (first == address(0) || second == address(0) || first == second || firstWeight == 0 || firstWeight >= 10000) revert InvalidConfiguration();
        firstRecipient = first;
        secondRecipient = second;
        weight = firstWeight;
    }

    function request() external payable override returns (uint256 id) {
        uint256 amount = msg.value;
        if (amount == 0) revert ZeroAmount();
        uint256 denominator = 10000;
        uint256 firstAmount = (amount / denominator) * weight + ((amount % denominator) * weight) / denominator;
        uint256 secondAmount = amount - firstAmount;
        id = nextId++;
        requests[id] = RequestData(amount, firstAmount, secondAmount, false);
        emit Requested(id, msg.sender, amount, firstAmount, secondAmount);
    }

    function execute(uint256 id) external override {
        RequestData storage item = requests[id];
        if (item.amount == 0) revert UnknownRequest();
        if (item.executed) revert AlreadyExecuted();
        item.executed = true;
        credits[firstRecipient] += item.firstAmount;
        credits[secondRecipient] += item.secondAmount;
        emit Executed(id, item.firstAmount, item.secondAmount);
    }

    function withdraw() external override {
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert NoCredit();
        credits[msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function requestInfo(uint256 id) external view override returns (uint256 amount, uint256 firstAmount, uint256 secondAmount, bool executed) {
        RequestData storage item = requests[id];
        if (item.amount == 0) revert UnknownRequest();
        return (item.amount, item.firstAmount, item.secondAmount, item.executed);
    }

    function configuration() external view override returns (address first, address second, uint256 firstWeight) {
        return (firstRecipient, secondRecipient, weight);
    }

    function creditOf(address account) external view override returns (uint256) {
        return credits[account];
    }
}
