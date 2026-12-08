// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract CragWeightedPool is IContract {
    IERC20 private immutable assetA;
    IERC20 private immutable assetB;
    uint256 private immutable cap;

    mapping(address => mapping(address => uint256)) private balances;
    mapping(address => uint256) private contributions;

    constructor(address tokenA_, address tokenB_, uint256 cap_) {
        assetA = IERC20(tokenA_);
        assetB = IERC20(tokenB_);
        cap = cap_;
    }

    function tokenA() external view override returns (address) {
        return address(assetA);
    }

    function tokenB() external view override returns (address) {
        return address(assetB);
    }

    function capPerAccount() external view override returns (uint256) {
        return cap;
    }

    function balanceOf(address account, address token) external view override returns (uint256) {
        return balances[account][token];
    }

    function contributed(address account) external view override returns (uint256) {
        return contributions[account];
    }

    function deposit(address token, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (token != address(assetA) && token != address(assetB)) revert UnknownToken();
        if (contributions[msg.sender] + amount > cap) revert CapExceeded();
        IERC20 asset = token == address(assetA) ? assetA : assetB;
        uint256 before = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = asset.balanceOf(address(this)) - before;
        balances[msg.sender][token] += received;
        contributions[msg.sender] += received;
        emit Deposited(msg.sender, token, amount, received);
    }

    function swap(address tokenIn, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (tokenIn != address(assetA) && tokenIn != address(assetB)) revert UnknownToken();
        if (balances[msg.sender][tokenIn] < amount) revert InsufficientBalance();
        address tokenOut = tokenIn == address(assetA) ? address(assetB) : address(assetA);
        balances[msg.sender][tokenIn] -= amount;
        balances[msg.sender][tokenOut] += amount;
        emit Swapped(msg.sender, tokenIn, tokenOut, amount);
    }

    function withdraw(address token, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (token != address(assetA) && token != address(assetB)) revert UnknownToken();
        if (balances[msg.sender][token] < amount) revert InsufficientBalance();
        balances[msg.sender][token] -= amount;
        IERC20 asset = token == address(assetA) ? assetA : assetB;
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, token, amount);
    }
}
