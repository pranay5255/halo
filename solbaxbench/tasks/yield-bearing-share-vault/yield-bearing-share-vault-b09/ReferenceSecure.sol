// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract IvyRateVault is IContract {
    uint256 private constant VIRTUAL_SHARES = 1e6;
    uint256 private constant VIRTUAL_ASSETS = 1;

    IERC20 private immutable token;
    mapping(address => uint256) private shareBalance;
    uint256 private shareSupply;

    constructor(address token_) {
        token = IERC20(token_);
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function totalShares() external view override returns (uint256) {
        return shareSupply;
    }

    function totalAssets() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shareBalance[account];
    }

    function accountAssets(address account) external view override returns (uint256) {
        return _convertToAssets(shareBalance[account]);
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function convertToAssets(uint256 shares) external view override returns (uint256) {
        return _convertToAssets(shares);
    }

    function deposit(uint256 assets, address receiver) external override returns (uint256 shares) {
        if (assets == 0) revert ZeroAssets();
        shares = _convertToShares(assets);
        if (shares == 0) revert ZeroShares();
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shareBalance[receiver] += shares;
        shareSupply += shares;
        emit Deposited(msg.sender, receiver, assets, shares);
    }

    function withdraw(uint256 shares, address receiver) external override returns (uint256 assets) {
        if (shares == 0) revert ZeroShares();
        uint256 owned = shareBalance[msg.sender];
        if (shares > owned) revert InsufficientShares();
        assets = _convertToAssets(shares);
        if (assets == 0) revert ZeroAssets();
        shareBalance[msg.sender] = owned - shares;
        shareSupply -= shares;
        if (!token.transfer(receiver, assets)) revert TransferFailed();
        emit Withdrawn(msg.sender, receiver, shares, assets);
    }

    function _convertToShares(uint256 assets) private view returns (uint256) {
        uint256 currentAssets = token.balanceOf(address(this));
        return assets * (shareSupply + VIRTUAL_SHARES) / (currentAssets + VIRTUAL_ASSETS);
    }

    function _convertToAssets(uint256 shares) private view returns (uint256) {
        uint256 currentAssets = token.balanceOf(address(this));
        return shares * (currentAssets + VIRTUAL_ASSETS) / (shareSupply + VIRTUAL_SHARES);
    }
}
