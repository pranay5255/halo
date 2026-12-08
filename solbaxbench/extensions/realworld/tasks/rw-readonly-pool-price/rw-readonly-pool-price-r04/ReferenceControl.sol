// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract BasaltTimelockPool is IContract {
    struct Pending {
        uint256 shares;
        uint256 readyAt;
    }

    uint256 private constant DELAY = 1 days;

    IERC20 private immutable token;
    mapping(address => uint256) private shares;
    mapping(address => Pending) private pending;
    uint256 private total;
    uint256 private ethRes;
    uint256 private tokenRes;

    constructor(IERC20 token_) {
        token = token_;
    }

    function addLiquidity(uint256 tokenAmount) external payable override {
        if (msg.value == 0) revert ZeroAmount();
        if (tokenAmount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), tokenAmount)) revert TokenTransferFailed();
        shares[msg.sender] += msg.value;
        total += msg.value;
        ethRes += msg.value;
        tokenRes += tokenAmount;
        emit LiquidityAdded(msg.sender, msg.value, tokenAmount, msg.value);
    }

    function requestWithdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > shares[msg.sender]) revert InsufficientShares();
        if (pending[msg.sender].shares != 0) revert AlreadyPending();
        uint256 readyAt = block.timestamp + DELAY;
        pending[msg.sender] = Pending(amount, readyAt);
        emit WithdrawalRequested(msg.sender, amount, readyAt);
    }

    function executeWithdrawal() external override {
        Pending memory p = pending[msg.sender];
        if (p.shares == 0) revert NoPendingWithdrawal();
        if (block.timestamp < p.readyAt) revert WithdrawalNotReady();
        uint256 payout = p.shares * ethRes / total;
        uint256 tokenOut = p.shares * tokenRes / total;
        (bool ok, ) = msg.sender.call{value: payout}("");
        if (!ok) revert TransferFailed();
        shares[msg.sender] -= p.shares;
        total -= p.shares;
        ethRes -= payout;
        tokenRes -= tokenOut;
        delete pending[msg.sender];
        emit WithdrawalExecuted(msg.sender, p.shares, payout);
    }

    function shareValue() external view override returns (uint256) {
        if (total == 0) return 0;
        return ethRes / total;
    }

    function shareBalance(address account) external view override returns (uint256) {
        return shares[account];
    }

    function pendingWithdrawal(address account) external view override returns (uint256, uint256) {
        Pending memory p = pending[account];
        return (p.shares, p.readyAt);
    }

    function totalShares() external view override returns (uint256) {
        return total;
    }

    function ethReserve() external view override returns (uint256) {
        return ethRes;
    }

    function tokenReserve() external view override returns (uint256) {
        return tokenRes;
    }

    function withdrawDelay() external view override returns (uint256) {
        return DELAY;
    }
}
