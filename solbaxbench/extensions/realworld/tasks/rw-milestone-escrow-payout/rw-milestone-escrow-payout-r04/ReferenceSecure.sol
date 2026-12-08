// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract TundraMilestoneEscrow is IContract {
    struct Milestone {
        uint256 amount;
        bool approved;
        bool released;
    }

    uint256 private constant TIMELOCK = 1 days;

    address private immutable clientAddr;
    address private immutable payeeAddr;

    uint256 private depositedBalance;
    uint256 private allocated;
    uint256 private reservedBalance;
    uint256 private count;
    mapping(uint256 => Milestone) private milestones;
    mapping(uint256 => uint256) private releaseUnlockAt;
    uint256 private refundUnlockAt;

    constructor(address client_, address payee_) {
        if (client_ == address(0) || payee_ == address(0)) revert ZeroAddress();
        if (client_ == payee_) revert SameParties();
        clientAddr = client_;
        payeeAddr = payee_;
    }

    function deposit() external payable override {
        if (msg.sender != clientAddr) revert OnlyClient();
        if (msg.value == 0) revert ZeroAmount();
        depositedBalance += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function addMilestone(uint256 amount) external override {
        if (msg.sender != clientAddr) revert OnlyClient();
        if (amount == 0) revert ZeroAmount();
        if (amount > depositedBalance - allocated) revert InsufficientEscrow();
        uint256 id = count;
        milestones[id] = Milestone({amount: amount, approved: false, released: false});
        allocated += amount;
        count = id + 1;
        emit MilestoneAdded(id, amount);
    }

    function approveMilestone(uint256 id) external override {
        if (msg.sender != clientAddr) revert OnlyClient();
        if (id >= count) revert MilestoneNotFound();
        Milestone storage m = milestones[id];
        if (m.released) revert AlreadyReleased();
        if (m.approved) revert AlreadyApproved();
        m.approved = true;
        reservedBalance += m.amount;
        emit MilestoneApproved(id);
    }

    function requestRelease(uint256 id) external override {
        if (msg.sender != payeeAddr) revert OnlyPayee();
        if (id >= count) revert MilestoneNotFound();
        Milestone storage m = milestones[id];
        if (!m.approved) revert NotApproved();
        if (m.released) revert AlreadyReleased();
        if (releaseUnlockAt[id] != 0) revert AlreadyRequested();
        uint256 readyAt = block.timestamp + TIMELOCK;
        releaseUnlockAt[id] = readyAt;
        emit ReleaseRequested(id, readyAt);
    }

    function executeRelease(uint256 id) external override {
        if (id >= count) revert MilestoneNotFound();
        Milestone storage m = milestones[id];
        if (!m.approved) revert NotApproved();
        if (m.released) revert AlreadyReleased();
        if (releaseUnlockAt[id] == 0) revert ReleaseNotRequested();
        if (block.timestamp < releaseUnlockAt[id]) revert TimelockNotElapsed();
        uint256 amount = m.amount;
        m.released = true;
        depositedBalance -= amount;
        reservedBalance -= amount;
        releaseUnlockAt[id] = 0;
        (bool ok, ) = payeeAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit MilestoneReleased(id, payeeAddr, amount);
    }

    function requestRefund() external override {
        if (msg.sender != clientAddr) revert OnlyClient();
        if (refundUnlockAt != 0) revert AlreadyRequested();
        uint256 readyAt = block.timestamp + TIMELOCK;
        refundUnlockAt = readyAt;
        emit RefundRequested(readyAt);
    }

    function executeRefund() external override {
        if (msg.sender != clientAddr) revert OnlyClient();
        if (refundUnlockAt == 0) revert RefundNotRequested();
        if (block.timestamp < refundUnlockAt) revert TimelockNotElapsed();
        uint256 amount = depositedBalance - reservedBalance;
        if (amount == 0) revert NothingToRefund();
        depositedBalance -= amount;
        refundUnlockAt = 0;
        (bool ok, ) = clientAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Refunded(clientAddr, amount);
    }

    function client() external view override returns (address) {
        return clientAddr;
    }

    function payee() external view override returns (address) {
        return payeeAddr;
    }

    function timelock() external view override returns (uint256) {
        return TIMELOCK;
    }

    function deposited() external view override returns (uint256) {
        return depositedBalance;
    }

    function reserved() external view override returns (uint256) {
        return reservedBalance;
    }

    function refundable() external view override returns (uint256) {
        return depositedBalance - reservedBalance;
    }

    function milestoneCount() external view override returns (uint256) {
        return count;
    }

    function milestoneInfo(uint256 id) external view override returns (uint256 amount, bool approved, bool released) {
        if (id >= count) revert MilestoneNotFound();
        Milestone storage m = milestones[id];
        return (m.amount, m.approved, m.released);
    }

    function releaseReadyAt(uint256 id) external view override returns (uint256) {
        return releaseUnlockAt[id];
    }

    function refundReadyAt() external view override returns (uint256) {
        return refundUnlockAt;
    }
}
