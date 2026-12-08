// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract HazelShareVault is IContract {
    IERC20 private immutable token;
    mapping(address => uint256) private shares;
    mapping(address => uint256) private pendingDeposits;
    mapping(address => uint256) private pendingRedeems;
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

    function pendingDepositOf(address account) external view override returns (uint256) {
        return pendingDeposits[account];
    }

    function pendingRedeemOf(address account) external view override returns (uint256) {
        return pendingRedeems[account];
    }

    function convertToShares(uint256 assets) external view override returns (uint256) {
        return _convertToShares(assets);
    }

    function convertToAssets(uint256 shareAmount) external view override returns (uint256) {
        return _convertToAssets(shareAmount);
    }

    function _convertToShares(uint256 assets) internal view returns (uint256) {
        uint256 supply = totalS;
        uint256 balance = token.balanceOf(address(this));
        if (supply == 0) return assets;
        return assets * supply / balance;
    }

    function _convertToAssets(uint256 shareAmount) internal view returns (uint256) {
        uint256 supply = totalS;
        if (supply == 0) return 0;
        return shareAmount * token.balanceOf(address(this)) / supply;
    }

    function requestDeposit(uint256 assets) external override {
        if (assets == 0) revert ZeroAmount();
        if (pendingDeposits[msg.sender] != 0 || pendingRedeems[msg.sender] != 0) revert PendingRequestExists();
        pendingDeposits[msg.sender] = assets;
        emit DepositRequested(msg.sender, assets);
    }

    function executeDeposit() external override returns (uint256 minted) {
        uint256 assets = pendingDeposits[msg.sender];
        if (assets == 0) revert NoPendingDeposit();
        minted = _convertToShares(assets);
        pendingDeposits[msg.sender] = 0;
        if (!token.transferFrom(msg.sender, address(this), assets)) revert TransferFailed();
        shares[msg.sender] += minted;
        totalS += minted;
        emit DepositExecuted(msg.sender, assets, minted);
    }

    function requestRedeem(uint256 shareAmount) external override {
        if (shareAmount == 0) revert ZeroAmount();
        if (shareAmount > shares[msg.sender]) revert InsufficientShares();
        if (pendingDeposits[msg.sender] != 0 || pendingRedeems[msg.sender] != 0) revert PendingRequestExists();
        pendingRedeems[msg.sender] = shareAmount;
        emit RedeemRequested(msg.sender, shareAmount);
    }

    function executeRedeem() external override returns (uint256 assets) {
        uint256 shareAmount = pendingRedeems[msg.sender];
        if (shareAmount == 0) revert NoPendingRedeem();
        assets = _convertToAssets(shareAmount);
        if (assets == 0) revert ZeroAmount();
        pendingRedeems[msg.sender] = 0;
        shares[msg.sender] -= shareAmount;
        totalS -= shareAmount;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        emit RedeemExecuted(msg.sender, shareAmount, assets);
    }
}
