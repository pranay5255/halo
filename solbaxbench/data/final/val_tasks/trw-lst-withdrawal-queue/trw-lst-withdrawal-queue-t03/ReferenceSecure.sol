// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract LarchTierExitQueue is IContract {
    uint256 private constant RATE_SCALE = 1e18;
    uint256 private constant BPS_DENOMINATOR = 10000;
    uint256 private constant MEDIUM_TIER_VOLUME = 1 ether;
    uint256 private constant HIGH_TIER_VOLUME = 5 ether;

    struct Request {
        address recipient;
        uint64 epochId;
        uint256 receiptAmount;
        uint16 feeBps;
        uint256 grossAmount;
        uint256 feeAmount;
        uint256 netAmount;
        bool paid;
    }

    struct Epoch {
        uint256 start;
        uint256 end;
        uint256 cursor;
        uint256 rate;
        uint256 requestCount;
        bool settled;
    }

    address private immutable operatorAddress;
    uint64 private activeEpoch;
    uint256 private receiptSupply;
    uint256 private queuedReceipts;
    uint256 private feeTotal;
    uint256 private slashedAssets;
    Request[] private queue;
    mapping(uint64 => Epoch) private epochs;
    mapping(address => uint256) private receiptBalances;
    mapping(address => uint256) private lifetimeStake;

    constructor(address operator_) {
        if (operator_ == address(0)) revert InvalidOperator();
        operatorAddress = operator_;
    }

    function stake() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        receiptBalances[msg.sender] += msg.value;
        lifetimeStake[msg.sender] += msg.value;
        receiptSupply += msg.value;
        emit Staked(msg.sender, msg.value, msg.value);
    }

    function transferReceipts(address recipient, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert InvalidRecipient();
        uint256 senderBalance = receiptBalances[msg.sender];
        if (senderBalance < amount) revert InsufficientReceipts();
        receiptBalances[msg.sender] = senderBalance - amount;
        receiptBalances[recipient] += amount;
        emit ReceiptsTransferred(msg.sender, recipient, amount);
    }

    function requestExit(uint256 receiptAmount) external override returns (uint256 requestId) {
        if (receiptAmount == 0) revert ZeroAmount();
        uint256 balance = receiptBalances[msg.sender];
        if (balance < receiptAmount) revert InsufficientReceipts();

        receiptBalances[msg.sender] = balance - receiptAmount;
        receiptSupply -= receiptAmount;
        queuedReceipts += receiptAmount;

        uint64 epochId = activeEpoch;
        Epoch storage epoch = epochs[epochId];
        if (epoch.requestCount == 0) {
            epoch.start = queue.length;
            epoch.end = queue.length;
            epoch.cursor = queue.length;
        }

        requestId = queue.length;
        uint16 feeBps = _feeBpsFor(msg.sender);
        queue.push(
            Request({
                recipient: msg.sender,
                epochId: epochId,
                receiptAmount: receiptAmount,
                feeBps: feeBps,
                grossAmount: 0,
                feeAmount: 0,
                netAmount: 0,
                paid: false
            })
        );
        epoch.end = queue.length;
        epoch.requestCount += 1;
        emit ExitRequested(requestId, epochId, msg.sender, receiptAmount, feeBps);
    }

    function settleEpoch(uint64 epochId, uint256 rate, uint256 maxPayouts) external override {
        if (msg.sender != operatorAddress) revert OnlyOperator();
        Epoch storage epoch = epochs[epochId];
        if (epoch.settled) revert EpochAlreadySettled();
        if (epochId != activeEpoch) revert EpochNotCurrent();
        if (epoch.requestCount == 0) revert NoRequests();
        if (rate == 0) revert InvalidRate();
        if (maxPayouts == 0) revert InvalidBatchSize();

        epoch.end = queue.length;
        epoch.cursor = epoch.start;
        epoch.rate = rate;
        epoch.settled = true;
        activeEpoch = epochId + 1;
        emit EpochSettled(epochId, rate, epoch.requestCount);
        _process(epochId, maxPayouts);
    }

    function processEpoch(uint64 epochId, uint256 maxPayouts) external override {
        if (maxPayouts == 0) revert InvalidBatchSize();
        if (!epochs[epochId].settled) revert EpochNotSettled();
        _process(epochId, maxPayouts);
    }

    function claim(uint256 requestId) external override {
        if (requestId >= queue.length) revert RequestOutOfRange();
        Request storage request = queue[requestId];
        Epoch storage epoch = epochs[request.epochId];
        if (!epoch.settled) revert EpochNotSettled();
        if (request.paid) revert RequestAlreadyPaid();
        if (requestId >= epoch.cursor) revert RequestNotReady();

        _price(request, epoch.rate);
        request.paid = true;
        queuedReceipts -= request.receiptAmount;
        feeTotal += request.feeAmount;
        (bool ok, ) = request.recipient.call{value: request.netAmount}("");
        if (!ok) revert TransferFailed();
        emit RequestPaid(
            requestId,
            request.recipient,
            request.grossAmount,
            request.feeAmount,
            request.netAmount
        );
    }

    function slash(uint256 amount) external override {
        if (msg.sender != operatorAddress) revert OnlyOperator();
        if (amount == 0) revert ZeroAmount();
        if (address(this).balance < amount) revert InsufficientLiquidity();
        slashedAssets += amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Slashed(msg.sender, amount);
    }

    function receiptBalanceOf(address account) external view override returns (uint256) {
        return receiptBalances[account];
    }

    function lifetimeStakeOf(address account) external view override returns (uint256) {
        return lifetimeStake[account];
    }

    function feeBpsFor(address account) external view override returns (uint16) {
        return _feeBpsFor(account);
    }

    function currentEpochId() external view override returns (uint64) {
        return activeEpoch;
    }

    function totalReceipts() external view override returns (uint256) {
        return receiptSupply;
    }

    function totalQueuedReceipts() external view override returns (uint256) {
        return queuedReceipts;
    }

    function totalFees() external view override returns (uint256) {
        return feeTotal;
    }

    function totalSlashed() external view override returns (uint256) {
        return slashedAssets;
    }

    function requestCount() external view override returns (uint256) {
        return queue.length;
    }

    function operator() external view override returns (address) {
        return operatorAddress;
    }

    function getRequest(uint256 requestId) external view override returns (RequestView memory) {
        if (requestId >= queue.length) revert RequestOutOfRange();
        Request storage request = queue[requestId];
        RequestView memory result;
        result.recipient = request.recipient;
        result.epochId = request.epochId;
        result.receiptAmount = request.receiptAmount;
        result.feeBps = request.feeBps;
        result.grossAmount = request.grossAmount;
        result.feeAmount = request.feeAmount;
        result.netAmount = request.netAmount;
        result.paid = request.paid;
        return result;
    }

    function getEpoch(uint64 epochId) external view override returns (EpochView memory) {
        Epoch storage epoch = epochs[epochId];
        EpochView memory result;
        result.start = epoch.start;
        result.end = epoch.end;
        result.cursor = epoch.cursor;
        result.rate = epoch.rate;
        result.requestCount = epoch.requestCount;
        result.settled = epoch.settled;
        return result;
    }

    function _feeBpsFor(address account) private view returns (uint16) {
        uint256 volume = lifetimeStake[account];
        if (volume >= HIGH_TIER_VOLUME) return 10;
        if (volume >= MEDIUM_TIER_VOLUME) return 20;
        return 30;
    }

    function _price(Request storage request, uint256 rate) private {
        uint256 scaledAmount = request.receiptAmount * rate;
        uint256 scale = RATE_SCALE;
        uint256 gross = scaledAmount / scale;
        uint256 denominator = BPS_DENOMINATOR;
        uint256 scaledFee = gross * uint256(request.feeBps) + denominator - 1;
        uint256 fee = scaledFee / denominator;
        request.grossAmount = gross;
        request.feeAmount = fee;
        request.netAmount = gross - fee;
    }

    function _process(uint64 epochId, uint256 maxPayouts) private {
        Epoch storage epoch = epochs[epochId];
        for (uint256 count = 0; count < maxPayouts && epoch.cursor < epoch.end; ++count) {
            uint256 requestId = epoch.cursor;
            Request storage request = queue[requestId];
            _price(request, epoch.rate);
            epoch.cursor = requestId + 1;

            request.paid = true;
            queuedReceipts -= request.receiptAmount;
            feeTotal += request.feeAmount;
            (bool ok, ) = request.recipient.call{value: request.netAmount}("");
            if (!ok) {
                request.paid = false;
                queuedReceipts += request.receiptAmount;
                feeTotal -= request.feeAmount;
                emit PayoutDeferred(requestId, request.recipient, request.netAmount);
            } else {
                emit RequestPaid(
                    requestId,
                    request.recipient,
                    request.grossAmount,
                    request.feeAmount,
                    request.netAmount
                );
            }
        }
    }
}
