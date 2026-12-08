// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TerraceMilestoneEscrow is IContract {
    struct Escrow {
        address client;
        address payee;
        address token;
        uint256 milestoneCount;
        uint256 nextMilestoneIndex;
        uint256 totalAmount;
        uint256 totalFunded;
        uint256 totalReleased;
    }

    address private immutable feeRecipient;
    uint256 private count;
    mapping(uint256 => Escrow) private escrows;
    mapping(uint256 => mapping(uint256 => uint256)) private milestoneAmountsByEscrow;

    constructor(address feeRecipient_) {
        if (feeRecipient_ == address(0)) revert ZeroAddress();
        feeRecipient = feeRecipient_;
    }

    function openEscrow(address payee, address token, uint256[] calldata milestoneAmounts)
        external
        override
        returns (uint256 escrowId)
    {
        if (payee == address(0) || token == address(0)) revert ZeroAddress();
        uint256 length = milestoneAmounts.length;
        if (length == 0) revert EmptyMilestones();

        uint256 total;
        for (uint256 i = 0; i < length; ++i) {
            uint256 amount = milestoneAmounts[i];
            if (amount == 0) revert ZeroAmount();
            total += amount;
        }

        escrowId = ++count;
        Escrow storage e = escrows[escrowId];
        e.client = msg.sender;
        e.payee = payee;
        e.token = token;
        e.milestoneCount = length;
        e.totalAmount = total;

        for (uint256 i = 0; i < length; ++i) {
            milestoneAmountsByEscrow[escrowId][i] = milestoneAmounts[i];
        }

        emit EscrowOpened(escrowId, msg.sender, payee, token, total, length);
    }

    function fundEscrow(uint256 escrowId, uint256 amount) external override {
        Escrow storage e = _requireEscrow(escrowId);
        if (msg.sender != e.client) revert NotClient();
        if (amount == 0) revert ZeroAmount();

        bool ok = IERC20(e.token).transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();

        e.totalFunded += amount;
        emit EscrowFunded(escrowId, msg.sender, amount, e.totalFunded);
    }

    function approveNextMilestone(uint256 escrowId) external override {
        Escrow storage e = _requireEscrow(escrowId);
        if (msg.sender != e.client) revert NotClient();
        uint256 index = e.nextMilestoneIndex;
        if (index >= e.milestoneCount) revert EscrowFullyReleased();

        uint256 gross = milestoneAmountsByEscrow[escrowId][index];
        if (e.totalFunded - e.totalReleased < gross) revert InsufficientFundedBalance();

        uint256 feeBps = _feeBps(e.totalReleased + gross);
        uint256 feeAmount = (gross * feeBps) / 10_000;
        uint256 netAmount = gross - feeAmount;

        e.nextMilestoneIndex = index + 1;
        e.totalReleased += gross;

        if (feeAmount != 0) {
            bool feeOk = IERC20(e.token).transfer(feeRecipient, feeAmount);
            if (!feeOk) revert TransferFailed();
        }

        bool payeeOk = IERC20(e.token).transfer(e.payee, netAmount);
        if (!payeeOk) revert TransferFailed();

        emit MilestoneApproved(escrowId, index, gross, feeAmount, netAmount, feeBps);
    }

    function escrowCount() external view override returns (uint256) {
        return count;
    }

    function getEscrow(uint256 escrowId)
        external
        view
        override
        returns (
            address client,
            address payee,
            address token,
            uint256 milestoneCount,
            uint256 nextMilestoneIndex,
            uint256 totalAmount,
            uint256 totalFunded,
            uint256 totalReleased
        )
    {
        Escrow storage e = _requireEscrowView(escrowId);
        return (
            e.client,
            e.payee,
            e.token,
            e.milestoneCount,
            e.nextMilestoneIndex,
            e.totalAmount,
            e.totalFunded,
            e.totalReleased
        );
    }

    function milestoneAmount(uint256 escrowId, uint256 index) external view override returns (uint256) {
        Escrow storage e = _requireEscrowView(escrowId);
        if (index >= e.milestoneCount) revert MilestoneOutOfRange();
        return milestoneAmountsByEscrow[escrowId][index];
    }

    function currentFeeBps(uint256 escrowId) external view override returns (uint256) {
        Escrow storage e = _requireEscrowView(escrowId);
        if (e.nextMilestoneIndex >= e.milestoneCount) {
            return 0;
        }
        uint256 gross = milestoneAmountsByEscrow[escrowId][e.nextMilestoneIndex];
        return _feeBps(e.totalReleased + gross);
    }

    function _requireEscrow(uint256 escrowId) private view returns (Escrow storage e) {
        e = escrows[escrowId];
        if (e.client == address(0)) revert EscrowNotFound();
    }

    function _requireEscrowView(uint256 escrowId) private view returns (Escrow storage e) {
        e = escrows[escrowId];
        if (e.client == address(0)) revert EscrowNotFound();
    }

    function _feeBps(uint256 cumulativeReleased) private pure returns (uint256) {
        if (cumulativeReleased <= 1_000_000) {
            return 500;
        }
        if (cumulativeReleased <= 5_000_000) {
            return 300;
        }
        return 100;
    }
}
