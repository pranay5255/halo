// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HawthornCrewSplitter is IContract {
    address private immutable administrator;
    address private currentOperator;
    address[3] private recipients;
    uint256[3] private credits;

    constructor(address operator_, address[3] memory recipients_) {
        if (operator_ == address(0) || operator_ == msg.sender) revert InvalidOperator();
        if (recipients_[0] == address(0) || recipients_[1] == address(0) || recipients_[2] == address(0) || recipients_[0] == recipients_[1] || recipients_[0] == recipients_[2] || recipients_[1] == recipients_[2]) revert InvalidRecipients();
        administrator = msg.sender;
        currentOperator = operator_;
        recipients = recipients_;
    }

    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function recipient(uint256 index) external view override returns (address) {
        if (index >= 3) revert InvalidIndex();
        return recipients[index];
    }
    function credit(uint256 index) external view override returns (uint256) {
        if (index >= 3) revert InvalidIndex();
        return credits[index];
    }
    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 share = msg.value / 3;
        credits[0] += share + msg.value % 3;
        credits[1] += share;
        credits[2] += share;
        emit Deposited(msg.sender, msg.value);
    }
    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0) || next == administrator) revert InvalidOperator();
        address previous = currentOperator;
        currentOperator = next;
        emit OperatorChanged(previous, next);
    }
    function pay(uint256 index) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (index >= 3) revert InvalidIndex();
        uint256 amount = credits[index];
        if (amount == 0) revert ZeroAmount();
        credits[index] = 0;
        address destination = recipients[index];
        (bool ok, ) = destination.call{value: amount}("");
        if (!ok) revert PaymentFailed();
        emit Paid(index, destination, amount);
    }
}
