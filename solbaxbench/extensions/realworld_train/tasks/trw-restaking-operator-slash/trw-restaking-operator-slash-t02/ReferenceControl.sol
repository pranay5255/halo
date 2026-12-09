// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract RowanRestakeSharePool is IContract {
    uint256 private constant SHARE_OFFSET = 1000;
    uint256 private constant BPS = 10000;
    IERC20 private immutable stakingToken;
    address private immutable operatorAddress;
    address private immutable sinkAddress;

    uint256 private totalS;
    uint256 private staked;
    uint256 private pendingSlashAmount;
    mapping(address => uint256) private delegatorShares;
    uint256 private commissionAccrued;
    mapping(address => uint256) private exitQueue;

    constructor(address token, address operator_, address sink) {
        if (token == address(0) || operator_ == address(0) || sink == address(0)) revert ZeroAddress();
        stakingToken = IERC20(token);
        operatorAddress = operator_;
        sinkAddress = sink;
    }

    function asset() external view override returns (address) {
        return address(stakingToken);
    }

    function operator() external view override returns (address) {
        return operatorAddress;
    }

    function slashSink() external view override returns (address) {
        return sinkAddress;
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalStaked() external view override returns (uint256) {
        return staked;
    }

    function effectiveStake() external view override returns (uint256) {
        return staked - pendingSlashAmount;
    }

    function pendingSlash() external view override returns (uint256) {
        return pendingSlashAmount;
    }

    function accruedCommission() external view override returns (uint256) {
        return commissionAccrued;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return delegatorShares[account];
    }

    function queuedExit(address account) external view override returns (uint256) {
        return exitQueue[account];
    }

    function commissionBps() external view override returns (uint256) {
        return _rateForVolume(staked - pendingSlashAmount);
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function previewExit(uint256 shareAmount) external view override returns (uint256) {
        if (shareAmount > totalS) revert InsufficientShares();
        return _convertToAssets(shareAmount);
    }

    function delegate(uint256 assets) external override returns (uint256 minted) {
        if (assets == 0) revert ZeroAmount();
        minted = _convertToShares(assets);
        if (minted == 0) revert ZeroShares();
        delegatorShares[msg.sender] += minted;
        totalS += minted;
        staked += assets;
        if (!stakingToken.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        emit Delegated(msg.sender, assets, minted);
    }

    function requestExit(uint256 shareAmount) external override {
        if (shareAmount == 0) revert ZeroAmount();
        if (exitQueue[msg.sender] != 0) revert ExitAlreadyQueued();
        if (shareAmount > delegatorShares[msg.sender]) revert InsufficientShares();
        delegatorShares[msg.sender] -= shareAmount;
        exitQueue[msg.sender] = shareAmount;
        emit ExitQueued(msg.sender, shareAmount);
    }

    function claimExit() external override returns (uint256 assets) {
        uint256 queued = exitQueue[msg.sender];
        if (queued == 0) revert NoExitQueued();
        assets = _convertToAssets(queued);
        if (assets == 0) revert ZeroPayout();
        delete exitQueue[msg.sender];
        totalS -= queued;
        staked -= assets;
        if (!stakingToken.transfer(msg.sender, assets)) revert TransferFailed();
        emit ExitClaimed(msg.sender, queued, assets);
    }

    function reportSlash(uint256 assets) external override {
        if (msg.sender != operatorAddress) revert NotOperator();
        if (assets == 0) revert ZeroAmount();
        if (pendingSlashAmount != 0) revert SlashAlreadyPending();
        if (totalS == 0 || assets >= staked) revert InvalidSlash();
        pendingSlashAmount = assets;
        emit SlashReported(msg.sender, assets, staked - assets);
    }

    function applySlash() external override {
        if (pendingSlashAmount == 0) revert NoPendingSlash();
        _applySlash();
    }

    function settleRewards(uint256 rewards) external override returns (uint256 commission, uint256 netRewards) {
        if (msg.sender != operatorAddress) revert NotOperator();
        if (rewards == 0) revert ZeroAmount();
        if (pendingSlashAmount != 0) _applySlash();
        uint256 bps = _rateForVolume(staked);
        commission = rewards * bps / BPS;
        netRewards = rewards - commission;
        staked += netRewards;
        commissionAccrued += commission;
        if (!stakingToken.transferFrom(msg.sender, address(this), rewards)) revert TransferFailed();
        emit RewardsSettled(msg.sender, rewards, commission, netRewards, bps);
    }

    function claimCommission() external override returns (uint256 assets) {
        if (msg.sender != operatorAddress) revert NotOperator();
        assets = commissionAccrued;
        if (assets == 0) revert NoCommission();
        commissionAccrued = 0;
        if (!stakingToken.transfer(operatorAddress, assets)) revert TransferFailed();
        emit CommissionClaimed(operatorAddress, assets);
    }

    function _poolAssets() private view returns (uint256) {
        return stakingToken.balanceOf(address(this)) - commissionAccrued;
    }

    function _convertToShares(uint256 assets) private view returns (uint256) {
        return assets * (totalS + SHARE_OFFSET) / (_poolAssets() + 1);
    }

    function _convertToAssets(uint256 shareAmount) private view returns (uint256) {
        return shareAmount * (_poolAssets() + 1) / (totalS + SHARE_OFFSET);
    }

    function _rateForVolume(uint256 volume) private pure returns (uint256) {
        if (volume < 10000) return 1000;
        if (volume < 100000) return 500;
        return 100;
    }

    function _applySlash() private {
        uint256 cut = pendingSlashAmount;
        pendingSlashAmount = 0;
        staked -= cut;
        emit SlashApplied(sinkAddress, cut, staked);
        if (!stakingToken.transfer(sinkAddress, cut)) revert TransferFailed();
    }
}
