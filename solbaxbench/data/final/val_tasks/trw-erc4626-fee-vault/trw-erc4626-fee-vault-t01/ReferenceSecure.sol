// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract FernhillFeeVault is IContract {
    uint256 private constant OFFSET = 1e6;
    uint256 private constant ENTRY_BPS = 10;
    uint256 private constant EXIT_BPS = 10;

    IERC20 private immutable assetToken;
    address private immutable recipient;
    uint256 private immutable cap;
    mapping(address => uint256) private shares;
    mapping(address => uint256) private contributed;
    uint256 private totalS;

    constructor(address token, address recipient_, uint256 cap_) {
        assetToken = IERC20(token);
        recipient = recipient_;
        cap = cap_;
    }

    function asset() external view override returns (address) {
        return address(assetToken);
    }

    function feeRecipient() external view override returns (address) {
        return recipient;
    }

    function accountCap() external view override returns (uint256) {
        return cap;
    }

    function totalShares() external view override returns (uint256) {
        return totalS;
    }

    function totalAssets() external view override returns (uint256) {
        return assetToken.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares[account];
    }

    function deposited(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        uint256 fee = assets * ENTRY_BPS / 10000;
        uint256 net = assets - fee;
        return net * (totalS + OFFSET) / (assetToken.balanceOf(address(this)) + 1);
    }

    function deposit(uint256 assets) external override returns (uint256 minted) {
        if (assets == 0) revert ZeroAmount();
        if (contributed[msg.sender] + assets > cap) revert CapExceeded();
        uint256 fee = assets * ENTRY_BPS / 10000;
        uint256 net = assets - fee;
        minted = net * (totalS + OFFSET) / (assetToken.balanceOf(address(this)) + 1);
        if (minted == 0) revert ZeroAmount();
        if (!assetToken.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        if (fee > 0) {
            if (!assetToken.transfer(recipient, fee)) revert TransferFailed();
        }
        shares[msg.sender] += minted;
        contributed[msg.sender] += assets;
        totalS += minted;
        emit Deposited(msg.sender, assets, fee, minted);
    }

    function redeem(uint256 shareAmount) external override returns (uint256 assets) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        uint256 gross = shareAmount * (assetToken.balanceOf(address(this)) + 1) / (totalS + OFFSET);
        if (gross == 0) revert ZeroAmount();
        uint256 fee = gross * EXIT_BPS / 10000;
        assets = gross - fee;
        shares[msg.sender] -= shareAmount;
        totalS -= shareAmount;
        if (assets > 0) {
            if (!assetToken.transfer(msg.sender, assets)) revert TransferFailed();
        }
        if (fee > 0) {
            if (!assetToken.transfer(recipient, fee)) revert TransferFailed();
        }
        emit Redeemed(msg.sender, shareAmount, assets, fee);
    }
}
