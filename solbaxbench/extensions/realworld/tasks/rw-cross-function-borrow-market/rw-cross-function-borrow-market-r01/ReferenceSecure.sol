// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WickerNativeBorrowMarket is IContract {
    uint256 private constant CAP = 5 ether;

    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    uint256 private totalCollateralAmount;
    uint256 private totalDebtAmount;

    function depositCollateral() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 next = collateral[msg.sender] + msg.value;
        if (next > CAP) revert CollateralCapExceeded();
        collateral[msg.sender] = next;
        totalCollateralAmount += msg.value;
        emit CollateralDeposited(msg.sender, msg.value);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 free = collateral[msg.sender] - debt[msg.sender];
        if (amount > free) revert ExcessiveBorrow();
        debt[msg.sender] += amount;
        totalDebtAmount += amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Borrowed(msg.sender, amount);
    }

    function repay() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > debt[msg.sender]) revert Overpayment();
        debt[msg.sender] -= msg.value;
        totalDebtAmount -= msg.value;
        emit Repaid(msg.sender, msg.value);
    }

    function exitCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 free = collateral[msg.sender] - debt[msg.sender];
        if (amount > free) revert InsufficientCollateral();
        collateral[msg.sender] -= amount;
        totalCollateralAmount -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit CollateralExited(msg.sender, amount);
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function totalCollateral() external view override returns (uint256) {
        return totalCollateralAmount;
    }

    function totalDebt() external view override returns (uint256) {
        return totalDebtAmount;
    }

    function maxCollateralPerAccount() external view override returns (uint256) {
        return CAP;
    }
}
