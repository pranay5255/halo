// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract JuniperYieldBatchVault is IContract {
    uint256 private constant OFFSET = 1e6;

    IERC20 private immutable token;
    mapping(address => uint256) private shareBalance;
    uint256 private supply;

    constructor(address token_) {
        token = IERC20(token_);
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function totalShares() external view override returns (uint256) {
        return supply;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalance[account];
    }

    function previewBatchDeposit(uint256[] calldata assetsList) external view override returns (uint256[] memory sharesList) {
        uint256 length = assetsList.length;
        if (length == 0) revert LengthMismatch();

        sharesList = new uint256[](length);
        uint256 openingAssets = token.balanceOf(address(this));
        uint256 runningAssets;
        uint256 runningShares;
        uint256 openingSupply = supply;

        for (uint256 i = 0; i < length; i++) {
            uint256 assetsIn = assetsList[i];
            if (assetsIn == 0) revert ZeroAmount();
            uint256 minted = _quote(assetsIn, openingAssets + runningAssets, openingSupply + runningShares);
            if (minted == 0) revert ZeroAmount();
            sharesList[i] = minted;
            runningAssets += assetsIn;
            runningShares += minted;
        }
    }

    function batchDeposit(address[] calldata recipients, uint256[] calldata assetsList) external override returns (uint256 totalMinted) {
        uint256 length = recipients.length;
        if (length == 0 || length != assetsList.length) revert LengthMismatch();

        uint256[] memory mintList = new uint256[](length);
        uint256 openingAssets = token.balanceOf(address(this));
        uint256 openingSupply = supply;
        uint256 runningAssets;
        uint256 runningShares;
        uint256 totalAssetsIn;

        for (uint256 i = 0; i < length; i++) {
            uint256 assetsIn = assetsList[i];
            if (assetsIn == 0) revert ZeroAmount();
            uint256 minted = _quote(assetsIn, openingAssets + runningAssets, openingSupply + runningShares);
            if (minted == 0) revert ZeroAmount();
            mintList[i] = minted;
            totalAssetsIn += assetsIn;
            runningAssets += assetsIn;
            runningShares += minted;
            totalMinted += minted;
        }

        if (!token.transferFrom(msg.sender, address(this), totalAssetsIn)) revert TransferFailed();

        for (uint256 i = 0; i < length; i++) {
            uint256 minted = mintList[i];
            address recipient = recipients[i];
            shareBalance[recipient] += minted;
            emit BatchEntryDeposited(msg.sender, recipient, assetsList[i], minted);
        }

        supply += totalMinted;
    }

    function redeem(uint256 shares) external override returns (uint256 assets) {
        if (shares == 0) revert ZeroAmount();
        uint256 holder = shareBalance[msg.sender];
        if (shares > holder) revert InsufficientShares();

        assets = shares * token.balanceOf(address(this)) / supply;
        if (assets == 0) revert ZeroAmount();

        shareBalance[msg.sender] = holder - shares;
        supply -= shares;

        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit Redeemed(msg.sender, shares, assets);
    }

    function _quote(uint256 assetsIn, uint256 currentAssets, uint256 currentSupply) private pure returns (uint256) {
        if (currentSupply == 0) return assetsIn;
        return assetsIn * currentSupply / currentAssets;
    }
}
