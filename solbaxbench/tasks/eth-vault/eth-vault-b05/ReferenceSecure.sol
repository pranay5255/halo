// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract BeaconWithdrawalDesk is IContract {
    address private immutable adminAccount;
    address private operatorAccount;
    mapping(address => uint256) private credits;
    mapping(address => uint256) private requests;

    constructor() {
        adminAccount = msg.sender;
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function operator() external view override returns (address) {
        return operatorAccount;
    }

    function available(address account) external view override returns (uint256) {
        return credits[account];
    }

    function pending(address account) external view override returns (uint256) {
        return requests[account];
    }

    function appointOperator(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        operatorAccount = account;
        emit OperatorAppointed(account);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        credits[msg.sender] += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function requestWithdrawal(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (requests[msg.sender] != 0) revert PendingExists();
        if (amount > credits[msg.sender]) revert InsufficientCredit();
        credits[msg.sender] -= amount;
        requests[msg.sender] = amount;
        emit WithdrawalRequested(msg.sender, amount);
    }

    function cancelWithdrawal() external override {
        uint256 amount = requests[msg.sender];
        if (amount == 0) revert NoPending();
        requests[msg.sender] = 0;
        credits[msg.sender] += amount;
        emit WithdrawalCancelled(msg.sender, amount);
    }

    function processWithdrawal(address payable account) external override {
        if (msg.sender != operatorAccount) revert NotOperator();
        uint256 amount = requests[account];
        if (amount == 0) revert NoPending();
        requests[account] = 0;
        (bool ok, ) = account.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit WithdrawalProcessed(account, amount);
    }
}
