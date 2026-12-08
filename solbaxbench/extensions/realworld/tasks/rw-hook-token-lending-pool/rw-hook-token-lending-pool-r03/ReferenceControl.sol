// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IHookERC20} from "./IContract.sol";

contract TansyHookTierPool is IContract {
    uint256 private constant BPS = 10000;
    IHookERC20 private immutable _token;
    mapping(address => uint256) private balances;
    mapping(address => uint256) private volumes;
    uint256 private total;
    uint256 private fees;

    constructor(IHookERC20 token_) {
        _token = token_;
    }

    function token() external view override returns (IHookERC20) {
        return _token;
    }

    function _bpsFor(uint256 volume) private pure returns (uint256) {
        if (volume < 1000e18) return 30;
        if (volume < 10000e18) return 20;
        if (volume < 100000e18) return 10;
        return 5;
    }

    function tierOf(address account) public view override returns (uint8) {
        uint256 volume = volumes[account];
        if (volume < 1000e18) return 0;
        if (volume < 10000e18) return 1;
        if (volume < 100000e18) return 2;
        return 3;
    }

    function feeBpsFor(address account) external view override returns (uint256) {
        return _bpsFor(volumes[account]);
    }

    function balanceOf(address account) external view override returns (uint256) {
        return balances[account];
    }

    function totalSupplied() external view override returns (uint256) {
        return total;
    }

    function feesAccrued() external view override returns (uint256) {
        return fees;
    }

    function lifetimeVolume(address account) external view override returns (uint256) {
        return volumes[account];
    }

    function supply(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 bps = _bpsFor(volumes[msg.sender]);
        uint256 fee = amount * bps / BPS;
        uint256 net = amount - fee;
        bool ok = _token.transferFrom(msg.sender, address(this), amount);
        if (!ok) revert TransferFailed();
        uint8 oldTier = tierOf(msg.sender);
        balances[msg.sender] += net;
        total += net;
        fees += fee;
        volumes[msg.sender] += amount;
        emit Supplied(msg.sender, amount, fee, net);
        uint8 newTier = tierOf(msg.sender);
        if (newTier != oldTier) emit TierChanged(msg.sender, newTier);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 balance = balances[msg.sender];
        if (amount > balance) revert InsufficientBalance();
        uint256 bps = _bpsFor(volumes[msg.sender]);
        uint256 fee = amount * bps / BPS;
        uint256 net = amount - fee;
        bool ok = _token.transfer(msg.sender, net);
        if (!ok) revert TransferFailed();
        uint8 oldTier = tierOf(msg.sender);
        balances[msg.sender] = balance - amount;
        total -= amount;
        fees += fee;
        volumes[msg.sender] += amount;
        emit Withdrawn(msg.sender, amount, fee, net);
        uint8 newTier = tierOf(msg.sender);
        if (newTier != oldTier) emit TierChanged(msg.sender, newTier);
    }

    function onTokenTransfer(address, address, uint256) external override {
        if (msg.sender != address(_token)) revert NotToken();
    }
}
