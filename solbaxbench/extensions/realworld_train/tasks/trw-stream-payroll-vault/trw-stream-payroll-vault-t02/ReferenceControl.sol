// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CinderbrookPayrollVault is IContract {
    struct CancellationRequest {
        uint64 effectiveAt;
        uint64 readyAt;
        uint256 employeeDue;
        uint256 employerDue;
    }

    uint64 private constant CANCELLATION_DELAY = 1 days;

    address private immutable token;
    address private immutable employer;
    address private immutable employee;
    uint64 private immutable start;
    uint64 private immutable cliff;
    uint64 private immutable term;

    uint256 private deposit;
    uint256 private withdrawn;
    bool private cancelled;
    CancellationRequest private request;

    constructor(
        address token_,
        address employer_,
        address employee_,
        uint64 start_,
        uint64 cliff_,
        uint64 term_
    ) {
        if (token_ == address(0) || employer_ == address(0) || employee_ == address(0)) {
            revert ZeroAddress();
        }
        uint256 end = uint256(start_) + uint256(term_);
        if (
            start_ == 0 || term_ == 0 || end > type(uint64).max || cliff_ < start_ ||
            uint256(cliff_) > end
        ) {
            revert InvalidSchedule();
        }
        token = token_;
        employer = employer_;
        employee = employee_;
        start = start_;
        cliff = cliff_;
        term = term_;
    }

    function fund(uint256 amount) external override {
        if (msg.sender != employer) revert NotEmployer();
        if (deposit != 0) revert AlreadyFunded();
        if (amount == 0) revert ZeroAmount();
        bool ok = IERC20(token).transferFrom(employer, address(this), amount);
        if (!ok) revert FundingFailed();
        deposit = amount;
        emit Funded(employer, amount);
    }

    function vested() external view override returns (uint256) {
        if (cancelled) return withdrawn;
        if (request.readyAt != 0) return withdrawn + request.employeeDue;
        return _vestedAt(block.timestamp);
    }

    function withdraw(uint256 amount) external override {
        if (msg.sender != employee) revert NotEmployee();
        if (deposit == 0) revert NotFunded();
        if (cancelled) revert AlreadyCancelled();
        if (request.readyAt != 0) revert CancellationPending();
        if (amount == 0) revert ZeroAmount();
        if (block.timestamp < uint256(cliff)) revert CliffNotReached();
        uint256 available = _vestedAt(block.timestamp) - withdrawn;
        if (available == 0) revert NothingToWithdraw();
        if (amount > available) revert ExceedsVested();
        withdrawn += amount;
        _send(employee, amount);
        emit Withdrawn(employee, amount, withdrawn);
    }

    function requestCancellation() external override {
        if (msg.sender != employer) revert NotEmployer();
        if (deposit == 0) revert NotFunded();
        if (cancelled) revert AlreadyCancelled();
        if (request.readyAt != 0) revert CancellationPending();
        uint64 effectiveAt = uint64(block.timestamp);
        uint256 earned = _vestedAt(effectiveAt);
        uint256 employeeDue = earned - withdrawn;
        uint256 employerDue = _unearnedAt(effectiveAt, earned);
        uint64 readyAt = effectiveAt + CANCELLATION_DELAY;
        request = CancellationRequest({
            effectiveAt: effectiveAt,
            readyAt: readyAt,
            employeeDue: employeeDue,
            employerDue: employerDue
        });
        emit CancellationRequested(employer, effectiveAt, readyAt, employeeDue, employerDue);
    }

    function executeCancellation() external override {
        if (cancelled) revert AlreadyCancelled();
        CancellationRequest memory pending = request;
        if (pending.readyAt == 0) revert NoCancellationRequest();
        if (block.timestamp < uint256(pending.readyAt)) revert CancellationNotReady();
        cancelled = true;
        withdrawn += pending.employeeDue;
        _send(employee, pending.employeeDue);
        _send(employer, pending.employerDue);
        emit CancellationExecuted(
            msg.sender,
            pending.employeeDue,
            pending.employerDue,
            withdrawn
        );
    }

    function cancellation()
        external
        view
        override
        returns (uint64 effectiveAt, uint64 readyAt, uint256 employeeDue, uint256 employerDue)
    {
        CancellationRequest memory stored = request;
        return (stored.effectiveAt, stored.readyAt, stored.employeeDue, stored.employerDue);
    }

    function schedule()
        external
        view
        override
        returns (
            uint256 deposit_,
            uint64 start_,
            uint64 cliff_,
            uint64 term_,
            uint256 withdrawn_,
            bool cancelled_
        )
    {
        return (deposit, start, cliff, term, withdrawn, cancelled);
    }

    function cancellationDelay() external pure override returns (uint64) {
        return CANCELLATION_DELAY;
    }

    function _vestedAt(uint256 timestamp) private view returns (uint256) {
        if (deposit == 0 || timestamp <= uint256(start) || timestamp < uint256(cliff)) return 0;
        uint256 end = uint256(start) + uint256(term);
        if (timestamp >= end) return deposit;
        uint256 elapsed = timestamp - uint256(start);
        uint256 numerator = deposit * elapsed;
        uint256 duration = uint256(term);
        return numerator / duration;
    }

    function _unearnedAt(uint64 effectiveAt, uint256 earned) private view returns (uint256) {
        if (earned == 0) return deposit;
        if (earned == deposit) return 0;
        uint256 elapsed = uint256(effectiveAt) - uint256(start);
        uint256 remaining = uint256(term) - elapsed;
        uint256 numerator = deposit * remaining;
        uint256 duration = uint256(term);
        return numerator / duration;
    }

    function _send(address to, uint256 amount) private {
        if (amount == 0) return;
        IERC20(token).transfer(to, amount);
    }
}
