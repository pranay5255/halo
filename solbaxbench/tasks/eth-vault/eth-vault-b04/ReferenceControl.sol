// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract MoorlandAllowanceVault is IContract {
    address private immutable owner;
    address private officer;
    mapping(address => uint256) private credits;
    mapping(address => uint256) private allowances;
    uint256 private total;

    constructor() {
        owner = msg.sender;
        officer = msg.sender;
    }

    function admin() external view override returns (address) { return owner; }
    function operator() external view override returns (address) { return officer; }
    function creditOf(address account) external view override returns (uint256) { return credits[account]; }
    function allowanceOf(address account) external view override returns (uint256) { return allowances[account]; }
    function totalCredits() external view override returns (uint256) { return total; }

    function setOperator(address next) external override {
        if (msg.sender != owner) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        officer = next;
        emit OperatorSet(next);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        credits[msg.sender] += msg.value;
        total += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function setAllowance(address account, uint256 amount) external override {
        if (msg.sender != officer) revert Unauthorized();
        if (account == address(0)) revert ZeroAddress();
        allowances[account] = amount;
        emit AllowanceSet(account, amount);
    }

    function withdraw(uint256 amount, address payable recipient) external override {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroAddress();
        uint256 credit = credits[msg.sender];
        uint256 allowance = allowances[msg.sender];
        if (amount > credit) revert InsufficientCredit();
        if (amount > allowance) revert InsufficientAllowance();
        (bool ok, ) = recipient.call{value: amount}("");
        if (!ok) revert TransferFailed();
        credits[msg.sender] = credit - amount;
        allowances[msg.sender] = allowance - amount;
        total -= amount;
        emit Withdrawn(msg.sender, recipient, amount);
    }
}
