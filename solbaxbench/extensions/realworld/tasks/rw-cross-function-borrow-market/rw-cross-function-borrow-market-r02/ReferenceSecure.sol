// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract GableCollateralMarket is IContract {
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(address => uint256) private pendingBorrow;

    function depositCollateral() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        collateral[msg.sender] += msg.value;
        emit CollateralDeposited(msg.sender, msg.value);
    }

    function requestBorrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (pendingBorrow[msg.sender] != 0) revert PendingBorrowExists();
        if (amount > collateral[msg.sender] / 2) revert InsufficientCollateral();
        pendingBorrow[msg.sender] = amount;
        emit BorrowRequested(msg.sender, amount);
    }

    function executeBorrow() external override {
        uint256 amount = pendingBorrow[msg.sender];
        if (amount == 0) revert NoPendingBorrow();
        pendingBorrow[msg.sender] = 0;
        if (debt[msg.sender] + amount > collateral[msg.sender] / 2) revert InsufficientCollateral();
        debt[msg.sender] += amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit BorrowExecuted(msg.sender, amount);
    }

    function repay() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > debt[msg.sender]) revert ExcessRepayment();
        debt[msg.sender] -= msg.value;
        emit Repaid(msg.sender, msg.value);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > collateral[msg.sender]) revert InsufficientCollateral();
        if (debt[msg.sender] * 2 > collateral[msg.sender] - amount) revert OutstandingDebt();
        collateral[msg.sender] -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function pendingBorrowOf(address account) external view override returns (uint256) {
        return pendingBorrow[account];
    }
}
