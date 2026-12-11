// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract SableUnbondingQueue is IContract {
    struct Account {
        uint256 contributed;
        uint256 receipts;
    }

    struct Request {
        address recipient;
        uint256 receiptAmount;
        bool claimed;
    }

    struct QueueState {
        uint256 queuedAmount;
        uint256 settledRate;
        uint256 claimCursor;
    }

    uint256 private constant RATE_SCALE = 1e18;
    uint256 private constant MAX_AUTO_PAYMENTS = 16;

    address private immutable operatorAccount;
    uint256 private immutable perAccountCap;

    mapping(address => Account) private accounts;
    Request[] private requests;
    QueueState private queue;

    constructor(address operator, uint256 accountCap) {
        if (operator == address(0) || accountCap == 0) revert InvalidConfiguration();
        operatorAccount = operator;
        perAccountCap = accountCap;
    }

    function contribute() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (queue.settledRate != 0) revert EpochSettled();

        Account storage account = accounts[msg.sender];
        if (msg.value > perAccountCap - account.contributed) revert ContributionCapExceeded();

        account.contributed += msg.value;
        account.receipts += msg.value;
        emit Contributed(msg.sender, msg.value, account.contributed);
    }

    function requestExit(uint256 receiptAmount) external override {
        if (receiptAmount == 0) revert ZeroAmount();

        Account storage account = accounts[msg.sender];
        if (receiptAmount > account.receipts) revert InsufficientReceipts();

        account.receipts -= receiptAmount;
        uint256 requestId = requests.length;
        requests.push(Request({recipient: msg.sender, receiptAmount: receiptAmount, claimed: false}));
        queue.queuedAmount += receiptAmount;

        emit ExitRequested(msg.sender, requestId, receiptAmount);
    }

    function settle(uint256 rate, uint256 maxPayments) external override {
        if (msg.sender != operatorAccount) revert OnlyOperator();
        if (queue.settledRate != 0) revert AlreadySettled();
        if (rate == 0 || rate > RATE_SCALE) revert InvalidRate();

        uint256 queuedAtSettlement = queue.queuedAmount;
        queue.settledRate = rate;
        emit Settled(rate, queuedAtSettlement);

        uint256 limit = requests.length;
        if (limit > maxPayments) limit = maxPayments;
        if (limit > MAX_AUTO_PAYMENTS) limit = MAX_AUTO_PAYMENTS;

        for (uint256 i = 0; i < limit; ++i) {
            _automaticPayout(i);
            queue.claimCursor = i + 1;
        }
    }

    function claim(uint256 requestId) external override {
        if (queue.settledRate == 0) revert NotSettled();
        if (requestId >= requests.length) revert UnknownRequest();

        Request storage request = requests[requestId];
        if (request.claimed) revert AlreadyClaimed();

        uint256 receiptAmount = request.receiptAmount;
        uint256 assets = _assetsFor(receiptAmount);
        request.claimed = true;
        queue.queuedAmount -= receiptAmount;

        if (assets != 0) {
            (bool ok, ) = request.recipient.call{value: assets}("");
            if (!ok) revert TransferFailed();
        }

        emit Claimed(requestId, request.recipient, assets);
    }

    function accountState(address account_) external view override returns (uint256 lifetimeContribution, uint256 receiptBalance) {
        Account storage account = accounts[account_];
        return (account.contributed, account.receipts);
    }

    function queueState() external view override returns (uint256 queuedReceiptAmount, uint256 settledRate, uint256 claimCursor) {
        return (queue.queuedAmount, queue.settledRate, queue.claimCursor);
    }

    function requestCount() external view override returns (uint256) {
        return requests.length;
    }

    function requestAt(uint256 requestId) external view override returns (address recipient, uint256 receiptAmount, bool claimed) {
        if (requestId >= requests.length) revert UnknownRequest();
        Request storage request = requests[requestId];
        return (request.recipient, request.receiptAmount, request.claimed);
    }

    function _automaticPayout(uint256 requestId) private {
        Request storage request = requests[requestId];
        if (request.claimed) return;

        uint256 receiptAmount = request.receiptAmount;
        uint256 assets = _assetsFor(receiptAmount);
        request.claimed = true;
        queue.queuedAmount -= receiptAmount;

        if (assets != 0) {
            (bool ok, ) = request.recipient.call{value: assets}("");
            if (!ok) {
                request.claimed = false;
                queue.queuedAmount += receiptAmount;
                return;
            }
        }

        emit Claimed(requestId, request.recipient, assets);
    }

    function _assetsFor(uint256 receiptAmount) private view returns (uint256) {
        return receiptAmount * queue.settledRate / RATE_SCALE;
    }
}
