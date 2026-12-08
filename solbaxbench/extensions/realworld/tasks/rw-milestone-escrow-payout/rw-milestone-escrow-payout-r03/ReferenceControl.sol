// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract WalnutMilestoneEscrow is IContract {
    struct Milestone {
        uint256 amount;
        bool approved;
        bool released;
    }

    address private immutable clientAddr;
    address private immutable payeeAddr;
    uint256 private depositedAmount;
    uint256 private totalPaidAmount;
    uint256 private fees;
    uint256 private allocated;
    Milestone[] private milestones;

    constructor(address client_, address payee_) {
        if (client_ == address(0) || payee_ == address(0)) revert ZeroAddress();
        clientAddr = client_;
        payeeAddr = payee_;
    }

    function client() external view override returns (address) {
        return clientAddr;
    }

    function payee() external view override returns (address) {
        return payeeAddr;
    }

    function deposited() external view override returns (uint256) {
        return depositedAmount;
    }

    function totalPaid() external view override returns (uint256) {
        return totalPaidAmount;
    }

    function feesCollected() external view override returns (uint256) {
        return fees;
    }

    function milestoneCount() external view override returns (uint256) {
        return milestones.length;
    }

    function milestone(uint256 index) external view override returns (uint256 amount, bool approved, bool released) {
        if (index >= milestones.length) revert InvalidMilestone();
        Milestone storage m = milestones[index];
        return (m.amount, m.approved, m.released);
    }

    function feeBps(uint256 cumulativeVolume) public pure override returns (uint256) {
        if (cumulativeVolume <= 10 ether) return 0;
        if (cumulativeVolume <= 100 ether) return 25;
        return 75;
    }

    function deposit() external payable override {
        if (msg.sender != clientAddr) revert NotClient();
        if (msg.value == 0) revert ZeroAmount();
        depositedAmount += msg.value;
        emit Deposited(msg.sender, msg.value);
    }

    function addMilestone(uint256 amount) external override {
        if (msg.sender != clientAddr) revert NotClient();
        if (amount == 0) revert ZeroAmount();
        if (allocated + amount > depositedAmount) revert AllocationExceedsDeposit();
        allocated += amount;
        milestones.push(Milestone({amount: amount, approved: false, released: false}));
        emit MilestoneAdded(milestones.length - 1, amount);
    }

    function approveMilestone(uint256 index) external override {
        if (msg.sender != clientAddr) revert NotClient();
        if (index >= milestones.length) revert InvalidMilestone();
        Milestone storage m = milestones[index];
        if (m.approved) revert MilestoneAlreadyApproved();
        m.approved = true;
        emit MilestoneApproved(index);
    }

    function releaseMilestone(uint256 index) external override {
        if (msg.sender != payeeAddr) revert NotPayee();
        if (index >= milestones.length) revert InvalidMilestone();
        Milestone storage m = milestones[index];
        if (!m.approved) revert MilestoneNotApproved();
        if (m.released) revert MilestoneAlreadyReleased();
        uint256 fee = m.amount * feeBps(totalPaidAmount) / 10_000;
        uint256 payout = m.amount - fee;
        if (address(this).balance < payout) revert InsufficientDeposit();
        (bool ok, ) = payeeAddr.call{value: payout}("");
        if (!ok) revert TransferFailed();
        m.released = true;
        totalPaidAmount += m.amount;
        fees += fee;
        emit MilestoneReleased(index, payeeAddr, m.amount, fee, payout);
    }

    function refund() external override {
        if (msg.sender != clientAddr) revert NotClient();
        uint256 amount = depositedAmount - totalPaidAmount;
        if (amount == 0) revert NoRefundAvailable();
        depositedAmount = totalPaidAmount;
        (bool ok, ) = clientAddr.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Refunded(clientAddr, amount);
    }
}
