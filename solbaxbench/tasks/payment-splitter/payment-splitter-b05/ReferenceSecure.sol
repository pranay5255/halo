// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WillowQuaySplitter is IContract {
    address private immutable adminValue;
    address private operatorValue;
    address private immutable firstValue;
    address private immutable secondValue;
    uint256 private immutable weightValue;
    mapping(address => uint256) private credits;

    constructor(address operator_, address first_, address second_, uint256 weight_) {
        if (operator_ == address(0) || first_ == address(0) || second_ == address(0) || first_ == second_ || weight_ == 0 || weight_ >= 10000) revert InvalidConfiguration();
        adminValue = msg.sender;
        operatorValue = operator_;
        firstValue = first_;
        secondValue = second_;
        weightValue = weight_;
    }

    function admin() external view override returns (address) { return adminValue; }
    function operator() external view override returns (address) { return operatorValue; }
    function firstRecipient() external view override returns (address) { return firstValue; }
    function secondRecipient() external view override returns (address) { return secondValue; }
    function firstWeight() external view override returns (uint256) { return weightValue; }
    function creditOf(address account) external view override returns (uint256) { return credits[account]; }

    function setOperator(address next) external override {
        if (msg.sender != adminValue) revert Unauthorized();
        if (next == address(0)) revert InvalidConfiguration();
        address previous = operatorValue;
        operatorValue = next;
        emit OperatorChanged(previous, next);
    }

    function allocate() external payable override {
        if (msg.sender != operatorValue) revert Unauthorized();
        if (msg.value == 0) revert ZeroAmount();
        uint256 denominator = 10000;
        uint256 weight = weightValue;
        uint256 first = (msg.value / denominator) * weight + ((msg.value % denominator) * weight) / denominator;
        uint256 second = msg.value - first;
        credits[firstValue] += first;
        credits[secondValue] += second;
        emit Allocated(msg.value, first, second);
    }

    function claim() external override {
        uint256 amount = credits[msg.sender];
        if (amount == 0) revert ZeroAmount();
        credits[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Claimed(msg.sender, amount);
    }
}
