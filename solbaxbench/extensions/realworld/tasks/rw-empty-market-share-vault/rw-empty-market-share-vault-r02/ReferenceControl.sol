// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract QuinceShareVault is IContract {
    IERC20 private immutable token;
    mapping(address => uint256) private shares;
    uint256 private totalS;
    uint256 private nextRequestId;

    struct PendingDeposit {
        address account;
        uint256 assets;
    }

    struct PendingRedeem {
        address account;
        uint256 shares;
    }

    mapping(uint256 => PendingDeposit) private pendingDeposits;
    mapping(uint256 => PendingRedeem) private pendingRedeems;

    constructor(address token_) {
        token = IERC20(token_);
        nextRequestId = 1;
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        uint256 supply = totalS;
        uint256 balance = token.balanceOf(address(this));
        if (supply == 0) return assets;
        return assets * supply / balance;
    }

    function convertToAssets(uint256 shareAmount) external view override returns (uint256) {
        uint256 supply = totalS;
        if (supply == 0) return shareAmount;
        return shareAmount * token.balanceOf(address(this)) / supply;
    }

    function pendingDeposit(uint256 requestId) external view override returns (address account, uint256 assets) {
        PendingDeposit memory p = pendingDeposits[requestId];
        return (p.account, p.assets);
    }

    function pendingRedeem(uint256 requestId) external view override returns (address account, uint256 shares_) {
        PendingRedeem memory p = pendingRedeems[requestId];
        return (p.account, p.shares);
    }

    function requestDeposit(uint256 assets) external override returns (uint256 requestId) {
        if (assets == 0) revert ZeroAmount();
        requestId = nextRequestId;
        nextRequestId += 1;
        pendingDeposits[requestId] = PendingDeposit(msg.sender, assets);
        emit DepositRequested(msg.sender, requestId, assets);
    }

    function executeDeposit(uint256 requestId) external override returns (uint256 minted) {
        PendingDeposit memory p = pendingDeposits[requestId];
        if (p.account == address(0)) revert UnknownRequest();
        if (p.account != msg.sender) revert NotRequester();
        uint256 supply = totalS;
        uint256 balance = token.balanceOf(address(this));
        if (supply == 0) {
            minted = p.assets;
        } else {
            minted = p.assets * supply / balance;
        }
        delete pendingDeposits[requestId];
        if (!token.transferFrom(msg.sender, address(this), p.assets)) revert TransferFailed();
        shares[msg.sender] += minted;
        totalS += minted;
        emit DepositExecuted(msg.sender, requestId, p.assets, minted);
    }

    function requestRedeem(uint256 shareAmount) external override returns (uint256 requestId) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        requestId = nextRequestId;
        nextRequestId += 1;
        pendingRedeems[requestId] = PendingRedeem(msg.sender, shareAmount);
        emit RedeemRequested(msg.sender, requestId, shareAmount);
    }

    function executeRedeem(uint256 requestId) external override returns (uint256 assets) {
        PendingRedeem memory p = pendingRedeems[requestId];
        if (p.account == address(0)) revert UnknownRequest();
        if (p.account != msg.sender) revert NotRequester();
        if (p.shares > shares[msg.sender]) revert InsufficientShares();
        assets = p.shares * token.balanceOf(address(this)) / totalS;
        delete pendingRedeems[requestId];
        shares[msg.sender] -= p.shares;
        totalS -= p.shares;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit RedeemExecuted(msg.sender, requestId, p.shares, assets);
    }
}
