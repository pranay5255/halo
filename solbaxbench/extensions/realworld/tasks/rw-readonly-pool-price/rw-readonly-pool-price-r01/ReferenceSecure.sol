// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BasaltPairPool is IContract {
    uint256 private constant CAP = 100 ether;
    uint256 private constant SCALE = 1e18;

    mapping(address => uint256) private shares;
    mapping(address => uint256) private contributed;
    uint256 private total;
    uint256 private nativeReserve;
    uint256 private tokenReserve;

    function contribute() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (contributed[msg.sender] + msg.value > CAP) revert CapExceeded();
        uint256 totalValue = nativeReserve + tokenReserve;
        uint256 minted = total == 0 ? msg.value : (msg.value * total) / totalValue;
        contributed[msg.sender] += msg.value;
        nativeReserve += msg.value;
        total += minted;
        shares[msg.sender] += minted;
        emit Contributed(msg.sender, msg.value, minted);
    }

    function seedAsset(address token, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!IERC20(token).transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        tokenReserve += amount;
        emit AssetSeeded(token, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroShares();
        if (shares[msg.sender] < amount) revert InsufficientShares();
        uint256 payout = (amount * nativeReserve) / total;
        shares[msg.sender] -= amount;
        total -= amount;
        nativeReserve -= payout;
        (bool ok, ) = msg.sender.call{value: payout}("");
        if (!ok) revert TransferFailed();
        emit Withdrawn(msg.sender, amount, payout);
    }

    function sharePrice() external view override returns (uint256) {
        if (total == 0) return 0;
        return ((nativeReserve + tokenReserve) * SCALE) / total;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares[account];
    }

    function contributedOf(address account) external view override returns (uint256) {
        return contributed[account];
    }

    function totalShares() external view override returns (uint256) {
        return total;
    }

    function maxContribution() external view override returns (uint256) {
        return CAP;
    }
}
