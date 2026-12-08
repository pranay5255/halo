// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HourglassLoanVault is IContract {
    struct PendingLoan {
        uint256 amount;
        uint64 executableAt;
    }

    uint256 private constant LOAN_DELAY = 1 days;
    uint256 private constant COLLATERAL_RATIO = 2;

    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(address => PendingLoan) private pending;
    uint256 private totalCollateralAmount;
    uint256 private totalDebtAmount;

    function depositCollateral() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        collateral[msg.sender] += msg.value;
        totalCollateralAmount += msg.value;
        emit CollateralDeposited(msg.sender, msg.value);
    }

    function requestLoan(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint64 queuedAmount = uint64(amount);
        if (queuedAmount == 0) revert ZeroAmount();
        uint64 executableAt = uint64(block.timestamp + LOAN_DELAY);
        pending[msg.sender] = PendingLoan({amount: queuedAmount, executableAt: executableAt});
        emit LoanRequested(msg.sender, queuedAmount, executableAt);
    }

    function executeLoan() external override {
        PendingLoan memory p = pending[msg.sender];
        if (p.amount == 0) revert NoPendingLoan();
        if (block.timestamp < p.executableAt) revert TimelockNotExpired();
        uint256 newDebt = debt[msg.sender] + p.amount;
        if (collateral[msg.sender] < newDebt * COLLATERAL_RATIO) revert InsufficientCollateral();
        pending[msg.sender] = PendingLoan({amount: 0, executableAt: 0});
        debt[msg.sender] = newDebt;
        totalDebtAmount += p.amount;
        (bool ok, ) = msg.sender.call{value: p.amount}("");
        if (!ok) revert TransferFailed();
        emit LoanExecuted(msg.sender, p.amount);
    }

    function repayLoan() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (msg.value > debt[msg.sender]) revert Overpayment();
        debt[msg.sender] -= msg.value;
        totalDebtAmount -= msg.value;
        emit LoanRepaid(msg.sender, msg.value);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > collateral[msg.sender]) revert InsufficientCollateral();
        uint256 remaining = collateral[msg.sender] - amount;
        if (remaining < debt[msg.sender] * COLLATERAL_RATIO) revert InsufficientCollateral();
        collateral[msg.sender] = remaining;
        totalCollateralAmount -= amount;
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

    function pendingLoan(address account) external view override returns (uint256 amount, uint64 executableAt) {
        PendingLoan memory p = pending[account];
        return (p.amount, p.executableAt);
    }

    function totalCollateral() external view override returns (uint256) {
        return totalCollateralAmount;
    }

    function totalDebt() external view override returns (uint256) {
        return totalDebtAmount;
    }
}
