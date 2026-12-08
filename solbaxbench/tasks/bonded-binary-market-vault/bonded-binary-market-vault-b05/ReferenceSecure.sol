// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract QuartzOutcomeVault is IContract {
    address private adminAddr;
    address private operatorAddr;
    bool private isConfigured;
    IERC20 private assetAddr;
    uint64 private close;
    uint16 private fee;
    bool private isFinalized;
    uint8 private winner;
    uint256 private poolAmount;
    uint256 private winPool;
    uint256 private fees;
    mapping(uint8 => uint256) private totals;
    mapping(uint8 => mapping(address => uint256)) private shares;

    constructor() {
        adminAddr = msg.sender;
    }

    modifier onlyAdmin() {
        if (msg.sender != adminAddr) revert NotAdmin();
        _;
    }

    modifier onlyOperator() {
        if (msg.sender != operatorAddr) revert NotOperator();
        _;
    }

    function setOperator(address newOperator) external override onlyAdmin {
        if (newOperator == address(0)) revert ZeroAddress();
        operatorAddr = newOperator;
        emit OperatorSet(newOperator);
    }

    function configureMarket(IERC20 asset, uint64 closeTime, uint256 feeBpsRaw) external override onlyAdmin {
        if (isConfigured) revert AlreadyConfigured();
        if (address(asset) == address(0)) revert InvalidAsset();
        if (closeTime <= block.timestamp) revert InvalidCloseTime();
        if (feeBpsRaw > type(uint16).max) revert FeeTooLarge();
        isConfigured = true;
        assetAddr = asset;
        close = closeTime;
        fee = uint16(feeBpsRaw);
        emit MarketConfigured(address(asset), closeTime, fee);
    }

    function deposit(uint256 amount, uint8 outcome) external override {
        if (!isConfigured) revert MarketNotConfigured();
        if (block.timestamp >= close) revert MarketClosed();
        if (outcome > 1) revert InvalidOutcome();
        if (amount == 0) revert ZeroAmount();
        uint256 feeAmount = amount * fee / 10000;
        uint256 net = amount - feeAmount;
        if (!assetAddr.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        fees += feeAmount;
        poolAmount += net;
        totals[outcome] += net;
        shares[outcome][msg.sender] += net;
        emit Deposited(msg.sender, outcome, amount, net, feeAmount);
    }

    function finalize(uint8 winningOutcome) external override onlyOperator {
        if (!isConfigured) revert MarketNotConfigured();
        if (isFinalized) revert AlreadyFinalized();
        if (block.timestamp < close) revert MarketNotClosed();
        if (winningOutcome > 1) revert InvalidOutcome();
        if (totals[winningOutcome] == 0) revert NoWinningShares();
        isFinalized = true;
        winner = winningOutcome;
        winPool = poolAmount;
        emit Finalized(winningOutcome);
    }

    function redeem() external override {
        if (!isFinalized) revert NotFinalized();
        uint256 userShares = shares[winner][msg.sender];
        if (userShares == 0) revert NoPosition();
        uint256 payout = userShares * winPool / totals[winner];
        shares[winner][msg.sender] = 0;
        poolAmount -= payout;
        if (!assetAddr.transfer(msg.sender, payout)) revert TransferFailed();
        emit Redeemed(msg.sender, payout);
    }

    function claimFees() external override onlyAdmin {
        uint256 amount = fees;
        if (amount == 0) revert ZeroAmount();
        fees = 0;
        if (!assetAddr.transfer(msg.sender, amount)) revert TransferFailed();
        emit FeesClaimed(msg.sender, amount);
    }

    function admin() external view override returns (address) {
        return adminAddr;
    }

    function operator() external view override returns (address) {
        return operatorAddr;
    }

    function configured() external view override returns (bool) {
        return isConfigured;
    }

    function asset() external view override returns (IERC20) {
        return assetAddr;
    }

    function closeTime() external view override returns (uint64) {
        return close;
    }

    function feeBps() external view override returns (uint16) {
        return fee;
    }

    function finalized() external view override returns (bool) {
        return isFinalized;
    }

    function winningOutcome() external view override returns (uint8) {
        return winner;
    }

    function sharesOf(uint8 outcome, address account) external view override returns (uint256) {
        return shares[outcome][account];
    }

    function totalOutcome(uint8 outcome) external view override returns (uint256) {
        return totals[outcome];
    }

    function pool() external view override returns (uint256) {
        return poolAmount;
    }

    function feesAccrued() external view override returns (uint256) {
        return fees;
    }
}
