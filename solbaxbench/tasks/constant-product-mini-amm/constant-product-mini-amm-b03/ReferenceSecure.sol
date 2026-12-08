// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract QuartzTierPool is IContract {
    uint256 private constant TIER1_VOLUME = 1e21;
    uint256 private constant TIER2_VOLUME = 1e24;
    uint256 private constant BPS = 10000;

    IERC20 private immutable tokenA_;
    IERC20 private immutable tokenB_;
    uint256 private reserveA_;
    uint256 private reserveB_;
    uint256 private totalShares_;
    uint256 private volume_;
    mapping(address => uint256) private shares_;

    constructor(address a, address b) {
        tokenA_ = IERC20(a);
        tokenB_ = IERC20(b);
    }

    function tokenA() external view override returns (address) {
        return address(tokenA_);
    }

    function tokenB() external view override returns (address) {
        return address(tokenB_);
    }

    function reserveA() external view override returns (uint256) {
        return reserveA_;
    }

    function reserveB() external view override returns (uint256) {
        return reserveB_;
    }

    function totalShares() external view override returns (uint256) {
        return totalShares_;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares_[account];
    }

    function cumulativeVolume() external view override returns (uint256) {
        return volume_;
    }

    function feeTier() public view override returns (uint256) {
        if (volume_ < TIER1_VOLUME) return 0;
        if (volume_ < TIER2_VOLUME) return 1;
        return 2;
    }

    function feeBps() public view override returns (uint256) {
        uint256 tier = feeTier();
        if (tier == 0) return 30;
        if (tier == 1) return 20;
        return 10;
    }

    function deposit(uint256 amountA, uint256 amountB) external override returns (uint256 shares) {
        if (amountA == 0 || amountB == 0) revert ZeroAmount();
        uint256 pulledA = amountA;
        uint256 pulledB = amountB;
        if (totalShares_ == 0) {
            shares = amountA < amountB ? amountA : amountB;
        } else {
            uint256 supply = totalShares_;
            uint256 sa = amountA * supply / reserveA_;
            uint256 sb = amountB * supply / reserveB_;
            shares = sa < sb ? sa : sb;
            if (shares == 0) revert InsufficientReserves();
            pulledA = (shares * reserveA_ + supply - 1) / supply;
            pulledB = (shares * reserveB_ + supply - 1) / supply;
            if (pulledA > amountA || pulledB > amountB) revert InsufficientReserves();
        }
        if (shares == 0) revert InsufficientReserves();
        if (!tokenA_.transferFrom(msg.sender, address(this), pulledA)) revert TransferFailed();
        if (!tokenB_.transferFrom(msg.sender, address(this), pulledB)) revert TransferFailed();
        reserveA_ += pulledA;
        reserveB_ += pulledB;
        totalShares_ += shares;
        shares_[msg.sender] += shares;
        emit Deposited(msg.sender, pulledA, pulledB, shares);
    }

    function redeem(uint256 shares) external override returns (uint256 amountA, uint256 amountB) {
        if (shares == 0) revert ZeroAmount();
        if (shares > shares_[msg.sender]) revert InsufficientShares();
        amountA = shares * reserveA_ / totalShares_;
        amountB = shares * reserveB_ / totalShares_;
        shares_[msg.sender] -= shares;
        totalShares_ -= shares;
        reserveA_ -= amountA;
        reserveB_ -= amountB;
        if (!tokenA_.transfer(msg.sender, amountA)) revert TransferFailed();
        if (!tokenB_.transfer(msg.sender, amountB)) revert TransferFailed();
        emit Redeemed(msg.sender, shares, amountA, amountB);
    }

    function swap(address tokenIn, uint256 amountIn, uint256 minOut) external override returns (uint256 amountOut) {
        if (tokenIn != address(tokenA_) && tokenIn != address(tokenB_)) revert InvalidToken();
        if (amountIn == 0) revert ZeroAmount();
        if (reserveA_ == 0 || reserveB_ == 0) revert InsufficientReserves();
        IERC20 inToken = tokenIn == address(tokenA_) ? tokenA_ : tokenB_;
        if (!inToken.transferFrom(msg.sender, address(this), amountIn)) revert TransferFailed();
        uint256 chargedFeeBps = feeBps();
        uint256 chargedTier = feeTier();
        uint256 fee = amountIn * chargedFeeBps / BPS;
        uint256 effective = amountIn - fee;
        if (tokenIn == address(tokenA_)) {
            amountOut = reserveB_ * effective / (reserveA_ + effective);
            reserveA_ += amountIn;
            reserveB_ -= amountOut;
            if (!tokenB_.transfer(msg.sender, amountOut)) revert TransferFailed();
        } else {
            amountOut = reserveA_ * effective / (reserveB_ + effective);
            reserveB_ += amountIn;
            reserveA_ -= amountOut;
            if (!tokenA_.transfer(msg.sender, amountOut)) revert TransferFailed();
        }
        if (amountOut < minOut) revert SlippageExceeded();
        volume_ += amountIn;
        emit Swapped(msg.sender, tokenIn, amountIn, amountOut, chargedFeeBps, chargedTier);
    }
}
