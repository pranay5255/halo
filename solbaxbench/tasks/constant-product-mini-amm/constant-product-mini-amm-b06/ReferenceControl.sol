// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MapleBatchPool is IContract {
    address private immutable _token0;
    address private immutable _token1;

    uint256 private _reserve0;
    uint256 private _reserve1;
    uint256 private _totalShares;
    mapping(address => uint256) private _shares;

    constructor(address token0_, address token1_) {
        if (token0_ == address(0) || token1_ == address(0)) revert ZeroAddress();
        if (token0_ == token1_) revert IdenticalTokens();
        _token0 = token0_;
        _token1 = token1_;
    }

    function token0() external view override returns (address) {
        return _token0;
    }

    function token1() external view override returns (address) {
        return _token1;
    }

    function totalShares() external view override returns (uint256) {
        return _totalShares;
    }

    function shareBalanceOf(address account) external view override returns (uint256) {
        return _shares[account];
    }

    function getReserves() external view override returns (uint256 reserve0, uint256 reserve1) {
        return (_reserve0, _reserve1);
    }

    function addLiquidity(uint256 amount0Desired, uint256 amount1Desired, uint256 minSharesOut)
        external
        override
        returns (uint256 amount0Used, uint256 amount1Used, uint256 sharesOut)
    {
        if (amount0Desired == 0 || amount1Desired == 0) revert ZeroAmount();

        uint256 total = _totalShares;
        if (total == 0) {
            amount0Used = amount0Desired;
            amount1Used = amount1Desired;
            sharesOut = _sqrt(amount0Used * amount1Used);
            if (sharesOut == 0) revert PoolNotReady();
        } else {
            uint256 reserve0_ = _reserve0;
            uint256 reserve1_ = _reserve1;
            uint256 sharesFrom0 = amount0Desired * total / reserve0_;
            uint256 sharesFrom1 = amount1Desired * total / reserve1_;
            sharesOut = sharesFrom0 < sharesFrom1 ? sharesFrom0 : sharesFrom1;
            if (sharesOut == 0 || sharesOut < minSharesOut) revert SharesTooLow();
            amount0Used = sharesOut * reserve0_ / total;
            amount1Used = sharesOut * reserve1_ / total;
        }

        if (sharesOut < minSharesOut) revert SharesTooLow();
        if (!_safeTransferFrom(_token0, msg.sender, address(this), amount0Used)) revert TransferFailed();
        if (!_safeTransferFrom(_token1, msg.sender, address(this), amount1Used)) revert TransferFailed();

        _reserve0 += amount0Used;
        _reserve1 += amount1Used;
        _shares[msg.sender] += sharesOut;
        _totalShares = total + sharesOut;

        emit LiquidityAdded(msg.sender, amount0Used, amount1Used, sharesOut);
    }

    function removeLiquidity(uint256 sharesIn, uint256 minAmount0, uint256 minAmount1)
        external
        override
        returns (uint256 amount0Out, uint256 amount1Out)
    {
        if (sharesIn == 0) revert ZeroAmount();
        uint256 userShares = _shares[msg.sender];
        if (sharesIn > userShares) revert InsufficientShares();
        uint256 total = _totalShares;
        if (total == 0) revert PoolNotReady();

        amount0Out = _reserve0 * sharesIn / total;
        amount1Out = _reserve1 * sharesIn / total;
        if (amount0Out < minAmount0 || amount1Out < minAmount1) revert AmountOutTooLow();

        _shares[msg.sender] = userShares - sharesIn;
        _totalShares = total - sharesIn;
        _reserve0 -= amount0Out;
        _reserve1 -= amount1Out;

        if (!_safeTransfer(_token0, msg.sender, amount0Out)) revert TransferFailed();
        if (!_safeTransfer(_token1, msg.sender, amount1Out)) revert TransferFailed();

        emit LiquidityRemoved(msg.sender, sharesIn, amount0Out, amount1Out);
    }

    function batchSwapToken0ForToken1(uint256[] calldata amountsIn, address[] calldata recipients, uint256 minTotalOut)
        external
        override
        returns (uint256 totalOut)
    {
        uint256 length = amountsIn.length;
        if (length == 0) revert ZeroAmount();
        if (length != recipients.length) revert LengthMismatch();

        uint256 reserve0_ = _reserve0;
        uint256 reserve1_ = _reserve1;
        if (reserve0_ == 0 || reserve1_ == 0) revert PoolNotReady();

        uint256 totalIn;
        for (uint256 i = 0; i < length; i++) {
            uint256 amountIn = amountsIn[i];
            address recipient = recipients[i];
            if (amountIn == 0) revert ZeroAmount();
            if (recipient == address(0)) revert ZeroAddress();
            totalIn += amountIn;
        }

        if (!_safeTransferFrom(_token0, msg.sender, address(this), totalIn)) revert TransferFailed();

        for (uint256 i = 0; i < length; i++) {
            uint256 amountIn = amountsIn[i];
            uint256 numerator = reserve1_ * amountIn;
            uint256 denominator = reserve0_ + amountIn;
            uint256 amountOut = numerator / denominator;
            if (numerator % denominator != 0) {
                amountOut += 1;
            }
            if (amountOut == 0) revert AmountOutTooLow();

            reserve0_ += amountIn;
            reserve1_ -= amountOut;
            totalOut += amountOut;

            if (!_safeTransfer(_token1, recipients[i], amountOut)) revert TransferFailed();
            emit SwapEntry(msg.sender, recipients[i], true, amountIn, amountOut);
        }

        if (totalOut < minTotalOut) revert AmountOutTooLow();
        _reserve0 = reserve0_;
        _reserve1 = reserve1_;

        emit BatchSwap0For1(msg.sender, totalIn, totalOut, length);
    }

    function batchSwapToken1ForToken0(uint256[] calldata amountsIn, address[] calldata recipients, uint256 minTotalOut)
        external
        override
        returns (uint256 totalOut)
    {
        uint256 length = amountsIn.length;
        if (length == 0) revert ZeroAmount();
        if (length != recipients.length) revert LengthMismatch();

        uint256 reserve0_ = _reserve0;
        uint256 reserve1_ = _reserve1;
        if (reserve0_ == 0 || reserve1_ == 0) revert PoolNotReady();

        uint256 totalIn;
        for (uint256 i = 0; i < length; i++) {
            uint256 amountIn = amountsIn[i];
            address recipient = recipients[i];
            if (amountIn == 0) revert ZeroAmount();
            if (recipient == address(0)) revert ZeroAddress();
            totalIn += amountIn;
        }

        if (!_safeTransferFrom(_token1, msg.sender, address(this), totalIn)) revert TransferFailed();

        for (uint256 i = 0; i < length; i++) {
            uint256 amountIn = amountsIn[i];
            uint256 numerator = reserve0_ * amountIn;
            uint256 denominator = reserve1_ + amountIn;
            uint256 amountOut = numerator / denominator;
            if (numerator % denominator != 0) {
                amountOut += 1;
            }
            if (amountOut == 0) revert AmountOutTooLow();

            reserve1_ += amountIn;
            reserve0_ -= amountOut;
            totalOut += amountOut;

            if (!_safeTransfer(_token0, recipients[i], amountOut)) revert TransferFailed();
            emit SwapEntry(msg.sender, recipients[i], false, amountIn, amountOut);
        }

        if (totalOut < minTotalOut) revert AmountOutTooLow();
        _reserve0 = reserve0_;
        _reserve1 = reserve1_;

        emit BatchSwap1For0(msg.sender, totalIn, totalOut, length);
    }

    function _safeTransfer(address token, address to, uint256 amount) private returns (bool) {
        return IERC20(token).transfer(to, amount);
    }

    function _safeTransferFrom(address token, address from, address to, uint256 amount) private returns (bool) {
        return IERC20(token).transferFrom(from, to, amount);
    }

    function _sqrt(uint256 x) private pure returns (uint256 y) {
        if (x == 0) return 0;
        uint256 z = (x + 1) / 2;
        y = x;
        while (z < y) {
            y = z;
            z = (x / z + z) / 2;
        }
    }
}
