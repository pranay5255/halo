// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract HarrowRestakePool is IContract {
    uint256 private constant OFFSET = 1000;
    uint256 private constant ACCOUNT_CAP = 100 ether;

    struct Totals {
        uint256 shares;
        uint256 staked;
    }

    struct Account {
        uint256 shares;
        uint256 contributed;
    }

    Totals private totals;
    mapping(address => Account) private accounts;
    address private immutable operatorAddr;

    constructor(address operator_) {
        if (operator_ == address(0)) revert ZeroAddress();
        operatorAddr = operator_;
    }

    receive() external payable {
        totals.staked += msg.value;
    }

    function operatorAddress() external view override returns (address) {
        return operatorAddr;
    }

    function accountCap() external view override returns (uint256) {
        return ACCOUNT_CAP;
    }

    function totalShares() external view override returns (uint256) {
        return totals.shares;
    }

    function totalStaked() external view override returns (uint256) {
        return totals.staked;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return accounts[account].shares;
    }

    function contributionOf(address account) external view override returns (uint256) {
        return accounts[account].contributed;
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _quoteShares(assets);
    }

    function delegateStake() external payable override returns (uint256 minted) {
        if (msg.value == 0) revert ZeroAmount();
        Account storage account = accounts[msg.sender];
        if (account.contributed + msg.value > ACCOUNT_CAP) {
            revert CapExceeded(ACCOUNT_CAP);
        }
        minted = _quoteShares(msg.value);
        if (minted == 0) revert ZeroAmount();
        account.contributed += msg.value;
        account.shares += minted;
        totals.shares += minted;
        totals.staked += msg.value;
        emit Delegated(msg.sender, msg.value, minted);
    }

    function withdraw(uint256 shareAmount) external override returns (uint256 assets) {
        if (shareAmount == 0) revert ZeroAmount();
        Account storage account = accounts[msg.sender];
        if (shareAmount > account.shares) revert InsufficientShares();
        assets = _quoteAssets(shareAmount);
        if (assets == 0) revert ZeroAmount();
        account.shares -= shareAmount;
        totals.shares -= shareAmount;
        totals.staked -= assets;
        (bool ok, ) = msg.sender.call{value: assets}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, shareAmount, assets);
    }

    function slash(uint256 amount) external override {
        if (msg.sender != operatorAddr) revert OnlyOperator();
        if (amount == 0) revert ZeroAmount();
        if (amount > totals.staked) revert SlashExceedsStake();
        totals.staked -= amount;
        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Slashed(msg.sender, amount, totals.staked);
    }

    function _quoteShares(uint256 assets) private view returns (uint256) {
        return assets * (totals.shares + OFFSET) / (totals.staked + 1);
    }

    function _quoteAssets(uint256 shareAmount) private view returns (uint256) {
        uint256 priced = shareAmount * (totals.staked + 1) / (totals.shares + OFFSET);
        uint256 proportional = shareAmount * totals.staked / totals.shares;
        return priced < proportional ? priced : proportional;
    }
}
