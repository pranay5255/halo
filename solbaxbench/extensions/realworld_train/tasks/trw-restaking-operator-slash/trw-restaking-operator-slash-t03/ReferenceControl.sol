// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SorrelTierRestakePool is IContract {
    uint256 private constant SHARE_OFFSET = 1000;
    uint256 private constant FEE_DENOMINATOR = 10000;
    uint256 private constant MID_TIER_VOLUME = 10000;
    uint256 private constant HIGH_TIER_VOLUME = 50000;

    struct ExitRequest {
        address account;
        uint256 shareAmount;
        bool settled;
    }

    struct SlashRecord {
        uint256 assets;
        uint256 stakeAfter;
    }

    IERC20 private immutable stakingToken;
    address private immutable operatorAddress;
    address private immutable slashRecipientAddress;
    mapping(address => bool) private operatorRegistry;
    mapping(address => uint256) private shareBalances;
    uint256 private totalS;
    uint256 private trackedStake;
    uint256 private queuedS;
    uint256 private accruedCommission;
    mapping(address => uint256) private settledVolume;
    mapping(uint256 => ExitRequest) private exitQueue;
    uint256 private nextExitId;
    mapping(uint256 => SlashRecord) private slashLedger;
    uint256 private slashEntries;

    constructor(address token, address operator, address slashRecipient) {
        if (token == address(0) || operator == address(0) || slashRecipient == address(0)) {
            revert ZeroAddress();
        }
        stakingToken = IERC20(token);
        operatorAddress = operator;
        slashRecipientAddress = slashRecipient;
        operatorRegistry[operator] = true;
    }

    function asset() external view override returns (address) {
        return address(stakingToken);
    }

    function operator() external view override returns (address) {
        return operatorAddress;
    }

    function slashRecipient() external view override returns (address) {
        return slashRecipientAddress;
    }

    function isOperator(address account) external view override returns (bool) {
        return operatorRegistry[account];
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalStake() external view override returns (uint256) {
        return trackedStake;
    }

    function queuedShares() external view override returns (uint256) {
        return queuedS;
    }

    function commission() external view override returns (uint256) {
        return accruedCommission;
    }

    function lifetimeVolume(address account) external view override returns (uint256) {
        return settledVolume[account];
    }

    function feeBps(address account) external view override returns (uint256) {
        return _feeBps(account);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalances[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function convertToAssets(uint256 shareAmount) external view override returns (uint256) {
        return _convertToAssets(shareAmount);
    }

    function slashCount() external view override returns (uint256) {
        return slashEntries;
    }

    function slashAt(uint256 slashId) external view override returns (uint256 assets, uint256 stakeAfter) {
        if (slashId >= slashEntries) revert UnknownSlash();
        SlashRecord storage record = slashLedger[slashId];
        return (record.assets, record.stakeAfter);
    }

    function exitCount() external view override returns (uint256) {
        return nextExitId;
    }

    function getExit(uint256 exitId) external view override returns (address account, uint256 shareAmount, bool settled) {
        ExitRequest storage request = exitQueue[exitId];
        if (request.account == address(0)) revert UnknownExit();
        return (request.account, request.shareAmount, request.settled);
    }

    function delegate(uint256 assets) external override returns (uint256 shares) {
        if (assets == 0) revert ZeroAmount();
        shares = _convertToShares(assets);
        if (shares == 0) revert ZeroShares();
        if (!stakingToken.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shareBalances[msg.sender] += shares;
        totalS += shares;
        trackedStake += assets;
        emit Delegated(msg.sender, assets, shares);
    }

    function requestExit(uint256 shareAmount) external override returns (uint256 exitId) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shareBalances[msg.sender]) revert InsufficientShares();
        shareBalances[msg.sender] -= shareAmount;
        queuedS += shareAmount;
        exitId = nextExitId;
        nextExitId = exitId + 1;
        exitQueue[exitId] = ExitRequest({account: msg.sender, shareAmount: shareAmount, settled: false});
        emit ExitQueued(exitId, msg.sender, shareAmount);
    }

    function settleExit(uint256 exitId) external override returns (uint256 netAssets) {
        ExitRequest storage request = exitQueue[exitId];
        if (request.account == address(0)) revert UnknownExit();
        if (request.settled) revert ExitAlreadySettled();
        uint256 shareAmount = request.shareAmount;
        uint256 grossAssets = _convertToAssets(shareAmount);
        uint256 feeAssets = grossAssets * _feeBps(request.account) / FEE_DENOMINATOR;
        netAssets = grossAssets - feeAssets;
        request.settled = true;
        totalS -= shareAmount;
        queuedS -= shareAmount;
        trackedStake -= grossAssets;
        settledVolume[request.account] += grossAssets;
        accruedCommission += feeAssets;
        if (netAssets != 0) {
            if (!stakingToken.transfer(request.account, netAssets)) revert TransferFailed();
        }
        emit ExitSettled(exitId, request.account, shareAmount, grossAssets, feeAssets, netAssets);
    }

    function reportSlash(uint256 assets) external override {
        if (!operatorRegistry[msg.sender]) revert NotOperator();
        if (assets == 0) revert ZeroAmount();
        if (assets >= trackedStake) revert SlashTooLarge();
        uint256 slashId = slashEntries;
        trackedStake -= assets;
        slashLedger[slashId] = SlashRecord({assets: assets, stakeAfter: trackedStake});
        slashEntries = slashId + 1;
        if (!stakingToken.transfer(slashRecipientAddress, assets)) revert TransferFailed();
        emit Slashed(slashId, assets, trackedStake);
    }

    function claimCommission(uint256 assets) external override {
        if (!operatorRegistry[msg.sender]) revert NotOperator();
        if (assets == 0) revert ZeroAmount();
        if (assets > accruedCommission) revert InsufficientCommission();
        accruedCommission -= assets;
        if (!stakingToken.transfer(operatorAddress, assets)) revert TransferFailed();
        emit CommissionClaimed(msg.sender, assets);
    }

    function _feeBps(address account) private view returns (uint256) {
        uint256 volume = settledVolume[account];
        if (volume >= HIGH_TIER_VOLUME) return 25;
        if (volume >= MID_TIER_VOLUME) return 50;
        return 100;
    }

    function _backing() private view returns (uint256) {
        return stakingToken.balanceOf(address(this)) - accruedCommission;
    }

    function _convertToShares(uint256 assets) private view returns (uint256) {
        uint256 supply = totalS;
        if (supply == 0) return assets * SHARE_OFFSET;
        return assets * supply / _backing();
    }

    function _convertToAssets(uint256 shareAmount) private view returns (uint256) {
        if (shareAmount == 0 || totalS == 0) return 0;
        return shareAmount * _backing() / totalS;
    }
}
