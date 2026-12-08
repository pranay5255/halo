// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract EmberlineBorrowMarket is IContract {
    struct Request {
        uint256 amount;
        uint256 unlockAt;
        bool executed;
    }

    uint256 private constant delay = 1 days;
    uint256 private nextRequestId;
    uint256 private totalCollateralAmount;
    uint256 private totalDebtAmount;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(uint256 => Request) private requests;

    function postCollateral() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        collateral[msg.sender] += msg.value;
        totalCollateralAmount += msg.value;
        emit CollateralPosted(msg.sender, msg.value);
    }

    function requestBorrow(uint256 amount) external override returns (uint256 requestId) {
        if (amount == 0) revert ZeroAmount();
        if (amount > collateral[msg.sender]) revert InsufficientCollateral();
        requestId = nextRequestId;
        nextRequestId += 1;
        requests[requestId] = Request({amount: amount, unlockAt: block.timestamp + delay, executed: false});
        emit BorrowRequested(msg.sender, requestId, amount, block.timestamp + delay);
    }

    function executeBorrow(uint256 requestId) external override {
        Request storage request = requests[requestId];
        if (request.unlockAt == 0) revert RequestNotFound();
        if (request.executed) revert RequestAlreadyExecuted();
        if (block.timestamp < request.unlockAt) revert DelayNotElapsed();
        request.executed = true;
        debt[msg.sender] += request.amount;
        totalDebtAmount += request.amount;
        emit BorrowExecuted(msg.sender, requestId, request.amount);
        (bool ok, ) = msg.sender.call{value: request.amount}("");
        if (!ok) revert TransferFailed();
    }

    function repay() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 userDebt = debt[msg.sender];
        if (userDebt == 0) revert NoOutstandingDebt();
        if (msg.value > userDebt) revert ExcessRepayment();
        debt[msg.sender] = userDebt - msg.value;
        totalDebtAmount -= msg.value;
        emit Repaid(msg.sender, msg.value);
    }

    function exitCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 userCollateral = collateral[msg.sender];
        if (amount > userCollateral) revert InsufficientCollateral();
        if (userCollateral - amount < debt[msg.sender]) revert InsufficientCollateral();
        collateral[msg.sender] = userCollateral - amount;
        totalCollateralAmount -= amount;
        emit CollateralExited(msg.sender, amount);
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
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

    function BORROW_DELAY() external view override returns (uint256) {
        return delay;
    }

    function getRequest(uint256 requestId) external view override returns (uint256 amount, uint256 unlockAt, bool executed) {
        Request storage request = requests[requestId];
        return (request.amount, request.unlockAt, request.executed);
    }
}
