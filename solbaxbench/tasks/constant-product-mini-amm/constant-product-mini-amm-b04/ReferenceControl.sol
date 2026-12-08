// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract ZephyrTimelockPool is IContract {
    struct Pending {
        address trader;
        bool aToB;
        uint256 amountIn;
        uint256 minOut;
        uint256 readyAt;
        bool exists;
    }

    IERC20 private immutable tokenA_;
    IERC20 private immutable tokenB_;
    uint256 private immutable delay_;
    mapping(address => uint256) private shares;
    uint256 private totalShares_;
    uint256 private reserveA_;
    uint256 private reserveB_;
    mapping(uint256 => Pending) private pendings;
    uint256 private nextId;

    constructor(address tokenA__, address tokenB__, uint256 delay__) {
        if (tokenA__ == address(0) || tokenB__ == address(0)) revert ZeroAddress();
        tokenA_ = IERC20(tokenA__);
        tokenB_ = IERC20(tokenB__);
        delay_ = delay__;
    }

    function tokenA() external view override returns (address) {
        return address(tokenA_);
    }

    function tokenB() external view override returns (address) {
        return address(tokenB_);
    }

    function delay() external view override returns (uint256) {
        return delay_;
    }

    function totalShares() external view override returns (uint256) {
        return totalShares_;
    }

    function balanceOf(address account) external view override returns (uint256) {
        return shares[account];
    }

    function reserveA() external view override returns (uint256) {
        return reserveA_;
    }

    function reserveB() external view override returns (uint256) {
        return reserveB_;
    }

    function pendingSwap(uint256 requestId) external view override returns (address trader, bool aToB, uint256 amountIn, uint256 minOut, uint256 readyAt) {
        Pending storage p = pendings[requestId];
        return (p.trader, p.aToB, p.amountIn, p.minOut, p.readyAt);
    }

    function addLiquidity(uint256 amountA, uint256 amountB) external override returns (uint256 minted) {
        if (amountA == 0 || amountB == 0) revert ZeroAmount();
        uint256 beforeA = tokenA_.balanceOf(address(this));
        uint256 beforeB = tokenB_.balanceOf(address(this));
        if (!tokenA_.transferFrom(msg.sender, address(this), amountA)) revert TransferFailed();
        if (!tokenB_.transferFrom(msg.sender, address(this), amountB)) revert TransferFailed();
        uint256 receivedA = tokenA_.balanceOf(address(this)) - beforeA;
        uint256 receivedB = tokenB_.balanceOf(address(this)) - beforeB;
        if (receivedA == 0 || receivedB == 0) revert InsufficientReserves();
        if (totalShares_ == 0) {
            minted = receivedA + receivedB;
        } else {
            uint256 sharesA = receivedA * totalShares_ / reserveA_;
            uint256 sharesB = receivedB * totalShares_ / reserveB_;
            minted = sharesA < sharesB ? sharesA : sharesB;
            if (minted == 0) revert InsufficientReserves();
        }
        shares[msg.sender] += minted;
        totalShares_ += minted;
        reserveA_ = tokenA_.balanceOf(address(this));
        reserveB_ = tokenB_.balanceOf(address(this));
        emit LiquidityAdded(msg.sender, receivedA, receivedB, minted);
    }

    function removeLiquidity(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > shares[msg.sender]) revert InsufficientShares();
        uint256 outA = reserveA_ * amount / totalShares_;
        uint256 outB = reserveB_ * amount / totalShares_;
        if (outA == 0 || outB == 0) revert InsufficientReserves();
        shares[msg.sender] -= amount;
        totalShares_ -= amount;
        if (!tokenA_.transfer(msg.sender, outA)) revert TransferFailed();
        if (!tokenB_.transfer(msg.sender, outB)) revert TransferFailed();
        reserveA_ = tokenA_.balanceOf(address(this));
        reserveB_ = tokenB_.balanceOf(address(this));
        emit LiquidityRemoved(msg.sender, amount, outA, outB);
    }

    function requestSwap(bool aToB, uint256 amountIn, uint256 minOut) external override returns (uint256 requestId) {
        if (amountIn == 0) revert ZeroAmount();
        IERC20 input = aToB ? tokenA_ : tokenB_;
        uint256 before = input.balanceOf(address(this));
        if (!input.transferFrom(msg.sender, address(this), amountIn)) revert TransferFailed();
        uint256 received = input.balanceOf(address(this)) - before;
        if (received == 0) revert InsufficientReserves();
        requestId = nextId;
        nextId += 1;
        pendings[requestId] = Pending({
            trader: msg.sender,
            aToB: aToB,
            amountIn: amountIn,
            minOut: minOut,
            readyAt: block.timestamp + delay_,
            exists: true
        });
        emit SwapRequested(requestId, msg.sender, aToB, amountIn, block.timestamp + delay_);
    }

    function executeSwap(uint256 requestId) external override {
        Pending storage p = pendings[requestId];
        if (!p.exists) revert UnknownRequest();
        if (block.timestamp < p.readyAt) revert NotReady();
        uint256 inReserve = p.aToB ? reserveA_ : reserveB_;
        uint256 outReserve = p.aToB ? reserveB_ : reserveA_;
        if (inReserve == 0 || outReserve == 0) revert InsufficientReserves();
        uint256 amountIn = p.amountIn;
        uint256 amountOut = (outReserve * amountIn * 997) / (inReserve * 1000 + amountIn * 997);
        if (amountOut == 0 || amountOut > outReserve) revert InsufficientReserves();
        if (amountOut < p.minOut) revert SlippageExceeded();
        address trader = p.trader;
        bool aToB = p.aToB;
        delete pendings[requestId];
        IERC20 output = aToB ? tokenB_ : tokenA_;
        if (!output.transfer(trader, amountOut)) revert TransferFailed();
        reserveA_ = tokenA_.balanceOf(address(this));
        reserveB_ = tokenB_.balanceOf(address(this));
        emit SwapExecuted(requestId, trader, aToB, amountIn, amountOut);
    }
}
