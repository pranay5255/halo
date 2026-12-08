// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract JunctureTierVault is IContract {
    uint256 private constant VIRTUAL_SHARES = 1_000_000;
    uint256 private constant VIRTUAL_ASSETS = 1_000_000;

    IERC20 private immutable token;
    mapping(address => uint256) private shareBalance;
    uint256 private totalShareSupply;

    constructor(address asset_) {
        token = IERC20(asset_);
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function totalShares() external view override returns (uint256) {
        return totalShareSupply;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalance[account];
    }

    function depositFeeBps(uint256 assets) public pure override returns (uint256) {
        if (assets < 100) return 300;
        if (assets < 1000) return 100;
        return 25;
    }

    function redeemFeeBps(uint256 grossAssets) public pure override returns (uint256) {
        if (grossAssets < 100) return 300;
        if (grossAssets < 1000) return 100;
        return 25;
    }

    function previewDeposit(uint256 assets) external view override returns (uint256 shares, uint256 fee) {
        if (assets == 0) revert ZeroAmount();
        fee = assets * depositFeeBps(assets) / 10_000;
        uint256 netAssets = assets - fee;
        if (netAssets == 0) revert ZeroAmount();
        shares = _convertToShares(netAssets);
        if (shares == 0) revert ZeroAmount();
    }

    function previewRedeem(uint256 shares) external view override returns (uint256 assetsOut, uint256 fee) {
        if (shares == 0) revert ZeroAmount();
        uint256 grossAssets = _convertToAssets(shares);
        if (grossAssets == 0) revert ZeroAmount();
        fee = grossAssets * redeemFeeBps(grossAssets) / 10_000;
        assetsOut = grossAssets - fee;
        if (assetsOut == 0) revert ZeroAmount();
    }

    function deposit(uint256 assets) external override returns (uint256 shares) {
        if (assets == 0) revert ZeroAmount();
        uint256 fee = assets * depositFeeBps(assets) / 10_000;
        uint256 netAssets = assets - fee;
        if (netAssets == 0) revert ZeroAmount();
        shares = _convertToShares(netAssets);
        if (shares == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shareBalance[msg.sender] += shares;
        totalShareSupply += shares;
        emit Deposited(msg.sender, assets, fee, shares);
    }

    function redeem(uint256 shares) external override returns (uint256 assetsOut) {
        if (shares == 0) revert ZeroAmount();
        uint256 owned = shareBalance[msg.sender];
        if (shares > owned) revert InsufficientShares();

        uint256 grossAssets = _convertToAssets(shares);
        if (grossAssets == 0) revert ZeroAmount();
        uint256 fee = grossAssets * redeemFeeBps(grossAssets) / 10_000;
        assetsOut = grossAssets - fee;
        if (assetsOut == 0) revert ZeroAmount();

        shareBalance[msg.sender] = owned - shares;
        totalShareSupply -= shares;
        if (!token.transfer(msg.sender, assetsOut)) revert TransferFailed();
        emit Redeemed(msg.sender, shares, grossAssets, fee, assetsOut);
    }

    function _convertToShares(uint256 netAssets) private view returns (uint256) {
        uint256 supply = totalShareSupply;
        if (supply == 0) {
            return netAssets;
        }
        uint256 assetsHeld = token.balanceOf(address(this));
        return netAssets * (supply + VIRTUAL_SHARES) / (assetsHeld + VIRTUAL_ASSETS);
    }

    function _convertToAssets(uint256 shares) private view returns (uint256) {
        uint256 supply = totalShareSupply;
        if (supply == 0) {
            return 0;
        }
        uint256 assetsHeld = token.balanceOf(address(this));
        return shares * (assetsHeld + VIRTUAL_ASSETS) / (supply + VIRTUAL_SHARES);
    }
}
