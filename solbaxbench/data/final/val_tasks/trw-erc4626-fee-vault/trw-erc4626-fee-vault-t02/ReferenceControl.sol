// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MorrowRequestFeeVault is IContract {
    uint256 private constant BPS = 10000;
    uint256 private constant OFFSET = 1000;

    struct Request {
        address account;
        uint256 shares;
        uint256 grossAssets;
        uint256 netAssets;
        bool executed;
    }

    IERC20 private immutable assetToken;
    address private immutable feeReceiver;
    uint256 private immutable entryFee;
    uint256 private immutable exitFee;

    mapping(address => uint256) private shareBalance;
    mapping(uint256 => Request) private requests;
    uint256 private totalS;
    uint256 private feesAccrued;
    uint256 private pending;
    uint256 private requestCount;

    constructor(address token, address feeRecipient, uint256 entryFeeBps, uint256 exitFeeBps) {
        if (token == address(0) || feeRecipient == address(0)) revert ZeroAddress();
        if (entryFeeBps > BPS || exitFeeBps > BPS) revert FeeTooHigh();
        assetToken = IERC20(token);
        feeReceiver = feeRecipient;
        entryFee = entryFeeBps;
        exitFee = exitFeeBps;
    }

    function asset() external view override returns (address) {
        return address(assetToken);
    }

    function feeRecipient() external view override returns (address) {
        return feeReceiver;
    }

    function entryFeeBps() external view override returns (uint256) {
        return entryFee;
    }

    function exitFeeBps() external view override returns (uint256) {
        return exitFee;
    }

    function virtualOffset() external view override returns (uint256) {
        return OFFSET;
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalAssets() external view override returns (uint256) {
        return _totalAssets();
    }

    function accruedFees() external view override returns (uint256) {
        return feesAccrued;
    }

    function pendingAssets() external view override returns (uint256) {
        return pending;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalance[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256 shares) {
        return _convertToShares(assets);
    }

    function previewDeposit(uint256 assets) external view override returns (uint256 shares, uint256 fee) {
        fee = _feeOn(assets, entryFee);
        shares = _convertToShares(assets - fee);
    }

    function previewRedeem(uint256 shares) external view override returns (uint256 grossAssets, uint256 fee, uint256 netAssets) {
        return _quoteRedeem(shares);
    }

    function getRequest(uint256 requestId) external view override returns (address account, uint256 shares, uint256 grossAssets, uint256 netAssets, bool executed) {
        Request storage request = requests[requestId];
        return (request.account, request.shares, request.grossAssets, request.netAssets, request.executed);
    }

    function deposit(uint256 assets) external override returns (uint256 shares) {
        if (assets == 0) revert ZeroAmount();
        uint256 fee = _feeOn(assets, entryFee);
        uint256 netAssets = assets - fee;
        shares = _convertToShares(netAssets);
        shareBalance[msg.sender] += shares;
        totalS += shares;
        feesAccrued += fee;
        if (!assetToken.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        emit Deposited(msg.sender, assets, fee, shares);
    }

    function requestRedeem(uint256 shares) external override returns (uint256 requestId) {
        if (shares == 0) revert ZeroAmount();
        if (shares > shareBalance[msg.sender]) revert InsufficientShares();
        (uint256 grossAssets, uint256 fee, uint256 netAssets) = _quoteRedeem(shares);
        if (netAssets == 0) revert ZeroPayout();
        shareBalance[msg.sender] -= shares;
        totalS -= shares;
        feesAccrued += fee;
        pending += netAssets;
        requestId = ++requestCount;
        requests[requestId] = Request(msg.sender, shares, grossAssets, netAssets, false);
        emit RedeemRequested(requestId, msg.sender, shares, grossAssets, fee, netAssets);
    }

    function executeRedeem(uint256 requestId) external override returns (uint256 assets) {
        Request storage request = requests[requestId];
        if (request.account == address(0)) revert RequestNotFound();
        if (request.executed) revert RequestAlreadyExecuted();
        request.executed = true;
        assets = request.netAssets;
        pending -= assets;
        address account = request.account;
        if (!assetToken.transfer(account, assets)) revert TransferFailed();
        emit RedeemExecuted(requestId, account, assets);
    }

    function collectFees() external override returns (uint256 amount) {
        if (msg.sender != feeReceiver) revert NotFeeRecipient();
        amount = feesAccrued;
        if (amount == 0) revert ZeroAmount();
        feesAccrued = 0;
        if (!assetToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit FeesCollected(msg.sender, amount);
    }

    function _totalAssets() private view returns (uint256) {
        return assetToken.balanceOf(address(this)) - feesAccrued - pending;
    }

    function _convertToShares(uint256 assets) private view returns (uint256) {
        uint256 supply = totalS;
        uint256 backing = _totalAssets();
        if (supply == 0) return assets;
        if (backing == 0) return 0;
        uint256 numerator = assets * supply;
        return numerator / backing;
    }

    function _quoteRedeem(uint256 shares) private view returns (uint256 grossAssets, uint256 fee, uint256 netAssets) {
        if (shares == 0 || totalS == 0) return (0, 0, 0);
        uint256 supply = totalS;
        uint256 backing = _totalAssets();
        uint256 numerator = shares * backing + supply - 1;
        grossAssets = numerator / supply;
        fee = _feeOn(grossAssets, exitFee);
        netAssets = grossAssets - fee;
    }

    function _feeOn(uint256 assets, uint256 rate) private pure returns (uint256) {
        if (assets == 0 || rate == 0) return 0;
        return (assets * rate + BPS - 1) / BPS;
    }
}
