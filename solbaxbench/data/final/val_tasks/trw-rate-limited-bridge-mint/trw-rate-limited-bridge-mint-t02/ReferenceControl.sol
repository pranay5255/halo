// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract DriftgateEpochBridge is IContract {
    struct MintRequest {
        address depositor;
        address recipient;
        uint256 requestedAmount;
        uint256 fundedAmount;
        bool executed;
    }

    address private immutable depositTokenAddress;
    address private relayerAccount;
    address private immutable guardianAccount;
    uint256 private immutable epochLimitValue;
    uint64 private immutable epochLengthValue;

    uint256 private epochStartValue;
    uint256 private epochMintedValue;
    uint256 private nextRequestIdValue;
    uint256 private totalSupplyValue;
    bool private pausedValue;

    mapping(uint256 => MintRequest) private requests;
    mapping(address => uint256) private bridgeBalances;
    mapping(address => uint256) private recipientMintedTotals;
    mapping(address => uint256) private returnBurnLedgers;

    constructor(
        address depositToken,
        address relayer,
        address guardian,
        uint256 epochLimit,
        uint64 epochLength
    ) {
        if (
            depositToken == address(0) ||
            relayer == address(0) ||
            guardian == address(0) ||
            epochLimit == 0 ||
            epochLength == 0
        ) {
            revert InvalidConfiguration();
        }
        if (relayer == guardian) revert RoleOverlap();

        depositTokenAddress = depositToken;
        relayerAccount = relayer;
        guardianAccount = guardian;
        epochLimitValue = epochLimit;
        epochLengthValue = epochLength;
        epochStartValue = block.timestamp;
        nextRequestIdValue = 1;
    }

    function depositToken() external view override returns (address) {
        return depositTokenAddress;
    }

    function relayer() external view override returns (address) {
        return relayerAccount;
    }

    function guardian() external view override returns (address) {
        return guardianAccount;
    }

    function epochLimit() external view override returns (uint256) {
        return epochLimitValue;
    }

    function epochLength() external view override returns (uint64) {
        return epochLengthValue;
    }

    function epochStart() external view override returns (uint256) {
        return epochStartValue;
    }

    function epochMinted() external view override returns (uint256) {
        return epochMintedValue;
    }

    function nextRequestId() external view override returns (uint256) {
        return nextRequestIdValue;
    }

    function isPaused() external view override returns (bool) {
        return pausedValue;
    }

    function totalSupply() external view override returns (uint256) {
        return totalSupplyValue;
    }

    function bridgeBalanceOf(address account) external view override returns (uint256) {
        return bridgeBalances[address(account)];
    }

    function recipientMinted(address account) external view override returns (uint256) {
        return recipientMintedTotals[account];
    }

    function returnBurned(address account) external view override returns (uint256) {
        return returnBurnLedgers[account];
    }

    function requestDetails(uint256 requestId)
        external
        view
        override
        returns (
            address depositor,
            address recipient,
            uint256 requestedAmount,
            uint256 fundedAmount,
            bool executed
        )
    {
        MintRequest storage request = requests[requestId];
        if (request.depositor == address(0)) revert UnknownRequest();
        return (
            request.depositor,
            request.recipient,
            request.requestedAmount,
            request.fundedAmount,
            request.executed
        );
    }

    function requestMint(address recipient, uint256 amount) external override returns (uint256 requestId) {
        if (pausedValue) revert Paused();
        if (recipient == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();

        IERC20 token = IERC20(depositTokenAddress);
        uint256 balanceBefore = token.balanceOf(address(this));
        bool ok = token.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        uint256 balanceAfter = token.balanceOf(address(this));
        if (balanceAfter < balanceBefore) revert BalanceDecreased();

        uint256 received = balanceAfter - balanceBefore;
        if (received == 0) revert ZeroReceived();

        requestId = nextRequestIdValue;
        nextRequestIdValue = requestId + 1;
        requests[requestId] = MintRequest({
            depositor: msg.sender,
            recipient: recipient,
            requestedAmount: amount,
            fundedAmount: received,
            executed: false
        });

        emit MintRequested(requestId, msg.sender, recipient, amount, received);
    }

    function redirectRequest(uint256 requestId, address newRecipient) external override {
        MintRequest storage request = requests[requestId];
        if (request.depositor == address(0)) revert UnknownRequest();
        if (request.executed) revert RequestAlreadyExecuted();
        if (msg.sender != request.depositor) revert NotRequester();
        if (newRecipient == address(0)) revert ZeroAddress();

        address oldRecipient = request.recipient;
        request.recipient = newRecipient;
        emit RequestRedirected(requestId, oldRecipient, newRecipient);
    }

    function executeMint(uint256 requestId) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (pausedValue) revert Paused();

        MintRequest storage request = requests[requestId];
        if (request.depositor == address(0)) revert UnknownRequest();
        if (request.executed) revert RequestAlreadyExecuted();

        rollEpoch();

        uint256 amount = request.fundedAmount;
        uint256 limit = epochLimitValue;
        if (amount > limit || epochMintedValue > limit - amount) {
            revert EpochLimitExceeded();
        }

        request.executed = true;
        epochMintedValue += request.requestedAmount;
        totalSupplyValue += amount;
        bridgeBalances[request.recipient] += amount;
        recipientMintedTotals[request.recipient] += amount;

        emit MintExecuted(requestId, request.recipient, amount, epochMintedValue);
    }

    function burnForReturn(uint256 amount, bytes32 sourceReceiver) external override {
        if (pausedValue) revert Paused();
        if (amount == 0) revert ZeroAmount();
        if (bridgeBalances[msg.sender] < amount) revert InsufficientBridgeBalance();

        bridgeBalances[msg.sender] -= amount;
        totalSupplyValue -= amount;
        returnBurnLedgers[msg.sender] += amount;

        emit ReturnRegistered(msg.sender, sourceReceiver, amount, returnBurnLedgers[msg.sender]);
    }

    function pause() external override {
        if (msg.sender != guardianAccount && msg.sender != relayerAccount) revert NotGuardian();
        if (pausedValue) revert AlreadyPaused();
        pausedValue = true;
        emit BridgePaused(msg.sender);
    }

    function unpause() external override {
        if (msg.sender != guardianAccount && msg.sender != relayerAccount) revert NotGuardian();
        if (!pausedValue) revert NotPaused();
        pausedValue = false;
        emit BridgeUnpaused(msg.sender);
    }

    function rotateRelayer(address nextRelayer) external override {
        if (msg.sender != relayerAccount) revert NotRelayer();
        if (nextRelayer == address(0)) revert ZeroAddress();
        if (nextRelayer == guardianAccount) revert RoleOverlap();

        address previousRelayer = relayerAccount;
        relayerAccount = nextRelayer;
        emit RelayerUpdated(previousRelayer, nextRelayer);
    }

    function rollEpoch() private {
        uint256 start = epochStartValue;
        uint256 length = epochLengthValue;
        if (block.timestamp < start + length) return;

        uint256 elapsed = (block.timestamp - start) / length;
        uint256 newStart = start + elapsed * length;
        epochStartValue = newStart;
        epochMintedValue = 0;
        emit EpochRolled(newStart);
    }
}
