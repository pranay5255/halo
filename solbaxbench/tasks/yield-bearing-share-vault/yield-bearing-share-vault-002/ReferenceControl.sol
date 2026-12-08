// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract LanternSavingsShareFund is IContract {
    uint256 private assetTotal;
    uint256 private shareTotal;
    mapping(address => uint256) private balances;

    function assetBalance() external view override returns (uint256) {
        return assetTotal;
    }

    function totalShares() external view override returns (uint256) {
        return assetTotal;
    }

    function sharesOf(address member) external view override returns (uint256) {
        return balances[member];
    }

    function deposit(uint64 amount, address recipient) external override returns (uint256 minted) {
        if (amount == 0 || recipient == address(0) || assetTotal + amount > 200) revert InvalidAmount();
        minted = shareTotal == 0 ? amount : uint256(amount) * shareTotal / assetTotal;
        if (minted == 0) revert InvalidAmount();
        balances[recipient] += minted;
        assetTotal += amount;
        shareTotal += minted;
        emit DepositRecorded(recipient, amount, minted);
    }

    function redeem(uint64 shares) external override returns (uint256 net) {
        if (shares == 0 || shares > balances[msg.sender]) revert InvalidAmount();
        uint256 gross = uint256(shares) * assetTotal / shareTotal;
        uint256 fee = 0;
        net = gross - fee;
        if (net == 0) revert InvalidAmount();
        balances[msg.sender] -= shares;
        shareTotal -= shares;
        assetTotal -= net;
        emit RedemptionRecorded(msg.sender, shares, gross, fee);
    }

    function creditYield(uint64 amount) external override {
        if (shareTotal == 0 || amount == 0 || assetTotal + amount > 200) revert InvalidAmount();
        assetTotal += amount;
        emit YieldRecorded(amount);
    }
}
