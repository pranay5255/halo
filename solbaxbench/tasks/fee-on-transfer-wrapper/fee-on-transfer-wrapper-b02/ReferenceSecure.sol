// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MallowReceiptWrapper is IContract {
    IERC20 private immutable asset;
    mapping(address => uint256) private balances;
    mapping(address => uint256) private deposits;
    mapping(address => uint256) private redemptions;
    uint256 private supply;
    bool private entered;

    constructor(address token_) {
        if (token_ == address(0)) revert BadToken();
        asset = IERC20(token_);
    }

    modifier locked() {
        if (entered) revert Busy();
        entered = true;
        _;
        entered = false;
    }

    function token() external view override returns (address) { return address(asset); }
    function balanceOf(address account) external view override returns (uint256) { return balances[account]; }
    function totalUnits() external view override returns (uint256) { return supply; }
    function pendingDeposit(address account) external view override returns (uint256) { return deposits[account]; }
    function pendingRedemption(address account) external view override returns (uint256) { return redemptions[account]; }

    function requestDeposit(uint256 amount) external override locked {
        if (amount == 0) revert ZeroAmount();
        if (deposits[msg.sender] != 0) revert PendingExists();
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = asset.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert ZeroAmount();
        deposits[msg.sender] = received;
        emit DepositRequested(msg.sender, received);
    }

    function executeDeposit() external override locked {
        uint256 received = deposits[msg.sender];
        if (received == 0) revert NoPending();
        delete deposits[msg.sender];
        uint256 units = received * 3 / 2;
        balances[msg.sender] += units;
        supply += units;
        emit DepositExecuted(msg.sender, received, units);
    }

    function requestRedemption(uint256 amount) external override locked {
        if (amount == 0) revert ZeroAmount();
        if (redemptions[msg.sender] != 0) revert PendingExists();
        uint256 numerator = amount * 3;
        uint256 denominator = 2;
        uint256 units = numerator / denominator;
        if (numerator % denominator != 0) units += 1;
        if (units > balances[msg.sender]) revert InsufficientUnits();
        balances[msg.sender] -= units;
        supply -= units;
        redemptions[msg.sender] = amount;
        emit RedemptionRequested(msg.sender, amount, units);
    }

    function executeRedemption() external override locked {
        uint256 amount = redemptions[msg.sender];
        if (amount == 0) revert NoPending();
        delete redemptions[msg.sender];
        if (!asset.transfer(msg.sender, amount)) revert TransferFailed();
        emit RedemptionExecuted(msg.sender, amount);
    }
}
