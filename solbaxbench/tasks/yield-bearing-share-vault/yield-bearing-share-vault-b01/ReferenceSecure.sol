// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract YieldShareVault is IContract {
    uint256 private constant OFFSET = 1e3;
    IERC20 private immutable token;
    mapping(address => uint256) private shares;
    uint256 private totalS;

    constructor(address token_) {
        token = IERC20(token_);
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
        return _convertToShares(assets);
    }

    function _convertToShares(uint256 assets) internal view returns (uint256) {
        return assets * (totalS + OFFSET) / (token.balanceOf(address(this)) + 1);
    }

    function deposit(uint256 assets) external override returns (uint256 minted) {
        if (assets == 0) revert ZeroAmount();
        minted = _convertToShares(assets);
        if (minted == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shares[msg.sender] += minted;
        totalS += minted;
        emit Deposited(msg.sender, assets, minted);
    }

    function redeem(uint256 shareAmount) external override returns (uint256 assets) {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        assets = shareAmount * (token.balanceOf(address(this)) + 1) / (totalS + OFFSET);
        if (assets == 0) revert ZeroAmount();
        shares[msg.sender] -= shareAmount;
        totalS -= shareAmount;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit Redeemed(msg.sender, shareAmount, assets);
    }
}
