// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract QuillmereBorrowMarket is IContract {
    uint256 private constant MAX_LTV_BPS = 8000;
    uint256 private constant BPS_DENOMINATOR = 10000;
    uint256 private constant TIER_ONE_THRESHOLD = 1 ether;
    uint256 private constant TIER_TWO_THRESHOLD = 5 ether;

    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(address => uint256) private lifetimeBorrowed;
    uint256 private totalCollateralAmount;

    function depositCollateral() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        collateral[msg.sender] += msg.value;
        totalCollateralAmount += msg.value;
        emit CollateralDeposited(msg.sender, msg.value);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 currentDebt = debt[msg.sender];
        uint256 maxDebt = collateral[msg.sender] * MAX_LTV_BPS / BPS_DENOMINATOR;
        if (currentDebt + amount > maxDebt) revert InsufficientCollateral();
        if (amount > address(this).balance) revert InsufficientLiquidity();

        uint256 oldTier = tierOf(msg.sender);
        uint256 fee = amount * feeBpsFor(msg.sender) / BPS_DENOMINATOR;
        uint256 net = amount - fee;

        debt[msg.sender] = currentDebt + amount;
        lifetimeBorrowed[msg.sender] += amount;
        uint256 newTier = tierOf(msg.sender);

        (bool ok, ) = msg.sender.call{value: net}("");
        if (!ok) revert TransferFailed();

        emit Borrowed(msg.sender, amount, fee, newTier);
        if (newTier != oldTier) emit TierAdvanced(msg.sender, newTier);
    }

    function repay() external payable override {
        if (msg.value == 0) revert ZeroAmount();
        uint256 currentDebt = debt[msg.sender];
        if (currentDebt == 0 || msg.value > currentDebt) revert DebtOutstanding();
        debt[msg.sender] = currentDebt - msg.value;
        emit Repaid(msg.sender, msg.value);
    }

    function exitCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 currentCollateral = collateral[msg.sender];
        if (amount > currentCollateral) revert InsufficientCollateral();
        uint256 remaining = currentCollateral - amount;
        if (debt[msg.sender] > remaining * MAX_LTV_BPS / BPS_DENOMINATOR) revert InsufficientCollateral();

        collateral[msg.sender] = remaining;
        totalCollateralAmount -= amount;

        (bool ok, ) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();

        emit CollateralExited(msg.sender, amount);
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function lifetimeBorrowedOf(address account) external view override returns (uint256) {
        return lifetimeBorrowed[account];
    }

    function tierOf(address account) public view override returns (uint256) {
        uint256 volume = lifetimeBorrowed[account];
        if (volume < TIER_ONE_THRESHOLD) return 0;
        if (volume < TIER_TWO_THRESHOLD) return 1;
        return 2;
    }

    function feeBpsFor(address account) public view override returns (uint256) {
        uint256 tier = tierOf(account);
        if (tier == 0) return 30;
        if (tier == 1) return 20;
        return 10;
    }

    function totalCollateral() external view override returns (uint256) {
        return totalCollateralAmount;
    }

    function availableLiquidity() external view override returns (uint256) {
        return address(this).balance;
    }
}
