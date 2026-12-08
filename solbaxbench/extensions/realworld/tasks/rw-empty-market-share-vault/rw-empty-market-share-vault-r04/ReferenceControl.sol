// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract TimberlineShareVault is IContract {
    uint256 private constant DELAY = 1 days;

    IERC20 private immutable token;
    mapping(address => uint256) private shares;
    uint256 private totalS;
    mapping(address => uint256) private pendingShares;
    mapping(address => uint256) private pendingUnlock;

    constructor(address token_) {
        token = IERC20(token_);
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function redeemDelay() external view override returns (uint256) {
        return DELAY;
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

    function pendingRedeem(address account) external view override returns (uint256, uint256) {
        return (pendingShares[account], pendingUnlock[account]);
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        uint256 supply = totalS;
        uint256 balance = token.balanceOf(address(this));
        if (supply == 0) return assets;
        return assets * supply / balance;
    }

    function convertToAssets(uint256 shareAmount) external view override returns (uint256) {
        uint256 supply = totalS;
        if (supply == 0) return 0;
        return shareAmount * token.balanceOf(address(this)) / supply;
    }

    function deposit(uint256 assets) external override returns (uint256 minted) {
        if (assets == 0) revert ZeroAmount();
        uint256 supply = totalS;
        uint256 balance = token.balanceOf(address(this));
        if (supply == 0) {
            minted = assets;
        } else {
            minted = assets * supply / balance;
        }
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shares[msg.sender] += minted;
        totalS += minted;
        emit Deposited(msg.sender, assets, minted);
    }

    function requestRedeem(uint256 shareAmount) external override returns (uint256 unlockTime) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        if (pendingShares[msg.sender] != 0) revert RequestAlreadyPending();
        unlockTime = block.timestamp + DELAY;
        pendingShares[msg.sender] = shareAmount;
        pendingUnlock[msg.sender] = unlockTime;
        emit RedeemRequested(msg.sender, shareAmount, unlockTime);
    }

    function cancelRedeem() external override {
        uint256 p = pendingShares[msg.sender];
        if (p == 0) revert NoPendingRequest();
        pendingShares[msg.sender] = 0;
        pendingUnlock[msg.sender] = 0;
        emit RedeemCancelled(msg.sender, p);
    }

    function executeRedeem() external override returns (uint256 assets) {
        uint256 p = pendingShares[msg.sender];
        if (p == 0) revert NoPendingRequest();
        if (block.timestamp < pendingUnlock[msg.sender]) revert DelayNotElapsed();
        uint256 supply = totalS;
        if (supply == 0) revert ZeroAmount();
        assets = p * token.balanceOf(address(this)) / supply;
        if (assets == 0) revert ZeroAmount();
        pendingShares[msg.sender] = 0;
        pendingUnlock[msg.sender] = 0;
        shares[msg.sender] -= p;
        totalS -= p;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit RedeemExecuted(msg.sender, p, assets);
    }
}
