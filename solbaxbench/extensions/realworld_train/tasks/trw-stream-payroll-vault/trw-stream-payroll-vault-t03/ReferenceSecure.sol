// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract HollowbrookStreamVault is IContract {
    address private immutable token;
    address private immutable employer;
    address private immutable employee;
    uint64 private immutable term;
    uint64 private immutable cliff;
    uint64 private immutable cancelDelay;

    uint256 private deposited;
    uint64 private startTime;
    uint256 private withdrawnEmployee;
    uint64 private cancelRequestTime;
    bool private cancelled;

    constructor(
        address token_,
        address employer_,
        address employee_,
        uint64 term_,
        uint64 cliff_,
        uint64 cancelDelay_
    ) {
        if (term_ == 0 || cliff_ > term_) revert InvalidSchedule();
        token = token_;
        employer = employer_;
        employee = employee_;
        term = term_;
        cliff = cliff_;
        cancelDelay = cancelDelay_;
    }

    function fund(uint256 amount) external override {
        if (msg.sender != employer) revert NotEmployer();
        if (amount == 0) revert ZeroAmount();
        if (startTime != 0) revert AlreadyFunded();
        deposited = amount;
        startTime = uint64(block.timestamp);
        (bool ok, bytes memory ret) = token.call(
            abi.encodeWithSelector(IERC20.transferFrom.selector, msg.sender, address(this), amount)
        );
        if (!ok || ret.length < 32 || !abi.decode(ret, (bool))) revert TransferFailed();
        emit Funded(msg.sender, amount);
    }

    function withdraw() external override {
        if (msg.sender != employee) revert NotEmployee();
        if (startTime == 0) revert NotFunded();
        uint256 due = _streamedAt(uint64(block.timestamp)) - withdrawnEmployee;
        if (due == 0) revert NothingVested();
        withdrawnEmployee += due;
        _pay(employee, due);
        emit EmployeePaid(msg.sender, due);
    }

    function requestCancel() external override {
        if (msg.sender != employer) revert NotEmployer();
        if (startTime == 0) revert NotFunded();
        if (cancelled) revert AlreadyCancelled();
        if (cancelRequestTime != 0) revert CancelAlreadyRequested();
        cancelRequestTime = uint64(block.timestamp);
        emit CancelRequested(msg.sender, uint64(block.timestamp) + cancelDelay);
    }

    function executeCancel() external override {
        if (msg.sender != employer) revert NotEmployer();
        if (cancelled) revert AlreadyCancelled();
        if (cancelRequestTime == 0) revert CancelNotRequested();
        if (block.timestamp < cancelRequestTime + cancelDelay) revert DelayNotPassed();
        uint256 employeeDue = _streamedAt(cancelRequestTime) - withdrawnEmployee;
        uint256 employerDue = deposited - withdrawnEmployee - employeeDue;
        cancelled = true;
        withdrawnEmployee += employeeDue;
        _pay(employee, employeeDue);
        _pay(employer, employerDue);
        emit Cancelled(employeeDue, employerDue);
    }

    function _streamedAt(uint256 timestamp) private view returns (uint256) {
        uint256 elapsed = timestamp - startTime;
        if (elapsed > term) elapsed = term;
        if (elapsed < cliff) return 0;
        return deposited * elapsed / term;
    }

    function _pay(address to, uint256 amount) private {
        (bool ok, bytes memory ret) = token.call(abi.encodeWithSelector(IERC20.transfer.selector, to, amount));
        if (!ok || ret.length < 32 || !abi.decode(ret, (bool))) revert TransferFailed();
    }

    function streamedAmount() external view override returns (uint256) {
        if (startTime == 0) return 0;
        return _streamedAt(uint64(block.timestamp));
    }

    function withdrawnByEmployee() external view override returns (uint256) {
        return withdrawnEmployee;
    }

    function depositAmount() external view override returns (uint256) {
        return deposited;
    }

    function cancelExecuteAt() external view override returns (uint64) {
        if (cancelRequestTime == 0) return 0;
        return cancelRequestTime + cancelDelay;
    }

    function isCancelled() external view override returns (bool) {
        return cancelled;
    }
}
