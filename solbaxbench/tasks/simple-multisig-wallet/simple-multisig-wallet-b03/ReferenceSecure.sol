// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract CypressTierMultisig is IContract {
    struct Transaction {
        address to;
        uint256 value;
        bytes data;
        uint256 approvals;
        bool executed;
    }

    address private immutable adminAccount;
    address private feeCollectorAccount;
    uint256 private immutable requiredThreshold;
    uint256 private signersTotal;
    uint256 private executedVolume;
    uint256 private firstVolumeBreakpoint;
    uint256 private secondVolumeBreakpoint;
    uint256 private firstTierFeeBps;
    uint256 private secondTierFeeBps;
    uint256 private thirdTierFeeBps;

    mapping(address => bool) private signerStatus;
    Transaction[] private transactions;
    mapping(uint256 => mapping(address => bool)) private approvalsBySigner;

    constructor(
        address[] memory signers_,
        uint256 threshold_,
        address initialFeeCollector,
        uint256 firstBreakpoint,
        uint256 secondBreakpoint,
        uint256 firstFee,
        uint256 secondFee,
        uint256 thirdFee
    ) {
        if (signers_.length == 0) revert BadThreshold();
        if (initialFeeCollector == address(0)) revert ZeroAddress();
        if (threshold_ == 0 || threshold_ > signers_.length) revert BadThreshold();
        _validateFeeSchedule(firstBreakpoint, secondBreakpoint, firstFee, secondFee, thirdFee);

        adminAccount = msg.sender;
        feeCollectorAccount = initialFeeCollector;
        requiredThreshold = threshold_;
        firstVolumeBreakpoint = firstBreakpoint;
        secondVolumeBreakpoint = secondBreakpoint;
        firstTierFeeBps = firstFee;
        secondTierFeeBps = secondFee;
        thirdTierFeeBps = thirdFee;

        for (uint256 i = 0; i < signers_.length; i++) {
            address signer = signers_[i];
            if (signer == address(0)) revert ZeroAddress();
            if (signerStatus[signer]) revert DuplicateSigner();
            signerStatus[signer] = true;
            signersTotal++;
        }
    }

    function admin() external view override returns (address) {
        return adminAccount;
    }

    function feeCollector() external view override returns (address) {
        return feeCollectorAccount;
    }

    function threshold() external view override returns (uint256) {
        return requiredThreshold;
    }

    function signerCount() external view override returns (uint256) {
        return signersTotal;
    }

    function isSigner(address account) external view override returns (bool) {
        return signerStatus[account];
    }

    function cumulativeVolume() external view override returns (uint256) {
        return executedVolume;
    }

    function currentFeeBps() external view override returns (uint256) {
        return _feeBpsForVolume(executedVolume);
    }

    function transactionCount() external view override returns (uint256) {
        return transactions.length;
    }

    function approvedBy(uint256 txId, address account) external view override returns (bool) {
        if (txId >= transactions.length) revert InvalidTransaction();
        return approvalsBySigner[txId][account];
    }

    function walletBalance() external view override returns (uint256) {
        return address(this).balance;
    }

    function getTransaction(uint256 txId)
        external
        view
        override
        returns (address to, uint256 value, bytes memory data, uint256 approvals, bool executed)
    {
        if (txId >= transactions.length) revert InvalidTransaction();
        Transaction storage txn = transactions[txId];
        return (txn.to, txn.value, txn.data, txn.approvals, txn.executed);
    }

    function deposit() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        emit Deposit(msg.sender, msg.value);
    }

    function setFeeCollector(address account) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        if (account == address(0)) revert ZeroAddress();
        feeCollectorAccount = account;
        emit FeeCollectorUpdated(account);
    }

    function setFeeSchedule(
        uint256 firstBreakpoint,
        uint256 secondBreakpoint,
        uint256 firstFee,
        uint256 secondFee,
        uint256 thirdFee
    ) external override {
        if (msg.sender != adminAccount) revert NotAdmin();
        _validateFeeSchedule(firstBreakpoint, secondBreakpoint, firstFee, secondFee, thirdFee);
        firstVolumeBreakpoint = firstBreakpoint;
        secondVolumeBreakpoint = secondBreakpoint;
        firstTierFeeBps = firstFee;
        secondTierFeeBps = secondFee;
        thirdTierFeeBps = thirdFee;
        emit FeeScheduleUpdated(firstBreakpoint, secondBreakpoint, firstFee, secondFee, thirdFee);
    }

    function submitTransaction(address to, uint256 value, bytes calldata data) external override returns (uint256 txId) {
        if (!signerStatus[msg.sender]) revert NotSigner();
        if (to == address(0)) revert ZeroAddress();
        txId = transactions.length;
        transactions.push(Transaction({to: to, value: value, data: data, approvals: 0, executed: false}));
        emit TransactionSubmitted(txId, msg.sender, to, value, data);
    }

    function approveTransaction(uint256 txId) external override {
        if (!signerStatus[msg.sender]) revert NotSigner();
        if (txId >= transactions.length) revert InvalidTransaction();
        Transaction storage txn = transactions[txId];
        if (txn.executed) revert AlreadyExecuted();
        if (approvalsBySigner[txId][msg.sender]) revert AlreadyApproved();
        approvalsBySigner[txId][msg.sender] = true;
        txn.approvals += 1;
        emit TransactionApproved(txId, msg.sender, txn.approvals);
    }

    function executeTransaction(uint256 txId) external override {
        if (!signerStatus[msg.sender]) revert NotSigner();
        if (txId >= transactions.length) revert InvalidTransaction();
        Transaction storage txn = transactions[txId];
        if (txn.executed) revert AlreadyExecuted();
        if (txn.approvals < requiredThreshold) revert ThresholdNotMet();

        uint256 feeBps = _feeBpsForVolume(executedVolume);
        uint256 feeAmount = (txn.value * feeBps) / 10_000;
        uint256 payout = txn.value - feeAmount;

        txn.executed = true;
        executedVolume += txn.value;

        if (feeAmount != 0) {
            (bool feeOk, ) = payable(feeCollectorAccount).call{value: feeAmount}("");
            if (!feeOk) revert TransferFailed();
        }

        (bool ok, ) = txn.to.call{value: payout}(txn.data);
        if (!ok) revert TransferFailed();

        emit TransactionExecuted(txId, msg.sender, txn.to, txn.value, feeAmount);
    }

    function _validateFeeSchedule(
        uint256 firstBreakpoint,
        uint256 secondBreakpoint,
        uint256 firstFee,
        uint256 secondFee,
        uint256 thirdFee
    ) private pure {
        if (firstBreakpoint >= secondBreakpoint) revert InvalidFeeSchedule();
        if (firstFee > 10_000 || secondFee > 10_000 || thirdFee > 10_000) revert InvalidFeeSchedule();
    }

    function _feeBpsForVolume(uint256 volume) private view returns (uint256) {
        if (volume < firstVolumeBreakpoint) {
            return firstTierFeeBps;
        }
        if (volume < secondVolumeBreakpoint) {
            return secondTierFeeBps;
        }
        return thirdTierFeeBps;
    }
}
