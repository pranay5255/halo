// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract FernhollowStreamVault is IContract {
    address private immutable token;
    address private immutable employer;
    address private immutable employee;
    uint64 private immutable term;
    uint256 private immutable capAmount;

    uint64 private startTime;
    uint256 private deposit;
    uint256 private paidAmount;
    bool private cancelledFlag;
    uint256 private frozenVested;
    mapping(address => uint256) private contributions;
    address[] private contributors;

    constructor(address token_, address employer_, address employee_, uint64 term_, uint256 cap_) {
        token = token_;
        employer = employer_;
        employee = employee_;
        term = term_;
        capAmount = cap_;
        startTime = uint64(block.timestamp);
    }

    function contribute(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 next = contributions[msg.sender] + amount;
        if (next > capAmount) revert CapExceeded();
        if (contributions[msg.sender] == 0) {
            contributors.push(msg.sender);
        }
        contributions[msg.sender] = next;
        deposit += amount;
        if (!IERC20(token).transferFrom(msg.sender, address(this), amount)) {
            revert TransferFailed();
        }
        emit Contributed(msg.sender, amount);
    }

    function claim() external override {
        if (msg.sender != employee) revert NotEmployee();
        uint256 owed = _vested() - paidAmount;
        if (owed == 0) revert NothingToClaim();
        paidAmount += owed;
        _pay(employee, owed);
        emit Claimed(msg.sender, owed);
    }

    function cancel() external override {
        if (msg.sender != employer) revert NotEmployer();
        if (cancelledFlag) revert AlreadyCancelled();
        uint256 vestedNow = _vested();
        frozenVested = vestedNow;
        cancelledFlag = true;
        uint256 vestedPay = vestedNow - paidAmount;
        if (vestedPay > 0) {
            paidAmount += vestedPay;
            _pay(employee, vestedPay);
        }
        uint256 refundable = deposit - vestedNow;
        uint256 distributed = 0;
        uint256 count = contributors.length;
        for (uint256 i = 0; i < count; i++) {
            address account = contributors[i];
            uint256 share = refundable * contributions[account] / deposit;
            if (share > 0) {
                distributed += share;
                _pay(account, share);
                emit Refunded(account, share);
            }
        }
        uint256 remainder = refundable - distributed;
        if (remainder > 0) {
            _pay(employer, remainder);
        }
        emit Cancelled(vestedPay, refundable);
    }

    function vested() external view override returns (uint256) {
        return _vested();
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributions[account];
    }

    function totalContributed() external view override returns (uint256) {
        return deposit;
    }

    function paidOut() external view override returns (uint256) {
        return paidAmount;
    }

    function cap() external view override returns (uint256) {
        return capAmount;
    }

    function isCancelled() external view override returns (bool) {
        return cancelledFlag;
    }

    function _vested() private view returns (uint256) {
        if (cancelledFlag) {
            return frozenVested;
        }
        uint256 elapsed = block.timestamp - startTime;
        if (elapsed < term / 2) {
            return 0;
        }
        if (elapsed >= term) {
            return deposit;
        }
        return deposit * elapsed / term;
    }

    function _pay(address to, uint256 amount) private {
        if (!IERC20(token).transfer(to, amount)) {
            revert TransferFailed();
        }
    }
}
