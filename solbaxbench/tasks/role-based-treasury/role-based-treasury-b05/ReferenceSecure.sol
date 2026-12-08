// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BriarBudgetDesk is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    mapping(address => uint256) private allowances;

    constructor() {
        adminAccount = msg.sender;
    }

    function administrator() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function allowanceOf(address recipient) external view override returns (uint256) {
        return allowances[recipient];
    }

    function balance() external view override returns (uint256) {
        return address(this).balance;
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Deposited(msg.sender, msg.value);
    }

    function appoint(address account) external override {
        if (msg.sender != adminAccount) revert NotAdministrator();
        operatorAccount = account;
        emit OperatorAppointed(account);
    }

    function setAllowance(address recipient, uint256 amount) external override {
        if (msg.sender != adminAccount) revert NotAdministrator();
        if (recipient == address(0)) revert ZeroRecipient();
        allowances[recipient] = amount;
        emit AllowanceSet(recipient, amount);
    }

    function pay(address payable recipient, uint256 amount) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        if (recipient == address(0)) revert ZeroRecipient();
        if (amount == 0) revert ZeroAmount();
        uint256 available = allowances[recipient];
        if (amount > available) revert AllowanceExceeded();
        if (amount > address(this).balance) revert InsufficientBalance();
        allowances[recipient] = available - amount;
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Paid(recipient, amount);
    }
}
