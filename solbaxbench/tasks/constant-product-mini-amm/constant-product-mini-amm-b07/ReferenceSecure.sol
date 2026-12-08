// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract SycamoreOffsetPool is IContract {
    uint256 private constant VIRTUAL_SHARES = 1e6;
    uint256 private constant FEE_NUMERATOR = 9970;
    uint256 private constant FEE_DENOMINATOR = 10000;

    IERC20 private immutable tokenX_;
    IERC20 private immutable tokenY_;
    uint256 private supply;
    mapping(address => uint256) private shares_;

    constructor(address tokenXAddress, address tokenYAddress) {
        if (tokenXAddress == address(0) || tokenYAddress == address(0)) revert ZeroAddress();
        tokenX_ = IERC20(tokenXAddress);
        tokenY_ = IERC20(tokenYAddress);
    }

    function tokenX() external view override returns (address) {
        return address(tokenX_);
    }

    function tokenY() external view override returns (address) {
        return address(tokenY_);
    }

    function reserveX() public view override returns (uint256) {
        return tokenX_.balanceOf(address(this));
    }

    function reserveY() public view override returns (uint256) {
        return tokenY_.balanceOf(address(this));
    }

    function totalShares() external view override returns (uint256) {
        return supply;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares_[account];
    }

    function deposit(uint256 amountX, uint256 amountY) external override returns (uint256 shares) {
        if (amountX == 0 || amountY == 0) revert ZeroAmount();
        uint256 shareX = amountX * (supply + VIRTUAL_SHARES) / (reserveX() + 1);
        uint256 shareY = amountY * (supply + VIRTUAL_SHARES) / (reserveY() + 1);
        shares = shareX < shareY ? shareX : shareY;
        if (shares == 0) revert InsufficientReserves();
        if (!tokenX_.transferFrom(msg.sender, address(this), amountX)) revert TransferFailed();
        if (!tokenY_.transferFrom(msg.sender, address(this), amountY)) revert TransferFailed();
        supply += shares;
        shares_[msg.sender] += shares;
        emit Deposited(msg.sender, amountX, amountY, shares);
    }

    function redeem(uint256 shares) external override returns (uint256 amountX, uint256 amountY) {
        if (shares == 0) revert ZeroAmount();
        if (shares > shares_[msg.sender]) revert InsufficientShares();
        uint256 currentSupply = supply;
        amountX = shares * (reserveX() + 1) / (currentSupply + VIRTUAL_SHARES);
        amountY = shares * (reserveY() + 1) / (currentSupply + VIRTUAL_SHARES);
        if (amountX == 0 && amountY == 0) revert ZeroAmount();
        shares_[msg.sender] -= shares;
        supply = currentSupply - shares;
        if (!tokenX_.transfer(msg.sender, amountX)) revert TransferFailed();
        if (!tokenY_.transfer(msg.sender, amountY)) revert TransferFailed();
        emit Redeemed(msg.sender, shares, amountX, amountY);
    }

    function swap(address tokenIn, uint256 amountIn, uint256 minOut) external override returns (uint256 amountOut) {
        if (tokenIn != address(tokenX_) && tokenIn != address(tokenY_)) revert InvalidToken();
        if (amountIn == 0) revert ZeroAmount();
        bool xIn = tokenIn == address(tokenX_);
        IERC20 inToken = xIn ? tokenX_ : tokenY_;
        IERC20 outToken = xIn ? tokenY_ : tokenX_;
        uint256 inReserve = xIn ? reserveX() : reserveY();
        uint256 outReserve = xIn ? reserveY() : reserveX();
        if (inReserve == 0 || outReserve == 0) revert InsufficientReserves();
        if (!inToken.transferFrom(msg.sender, address(this), amountIn)) revert TransferFailed();
        uint256 effective = amountIn * FEE_NUMERATOR / FEE_DENOMINATOR;
        amountOut = outReserve * effective / (inReserve + effective);
        if (amountOut == 0) revert ZeroAmount();
        if (amountOut < minOut) revert SlippageExceeded();
        if (!outToken.transfer(msg.sender, amountOut)) revert TransferFailed();
        emit Swapped(msg.sender, tokenIn, amountIn, amountOut);
    }
}
