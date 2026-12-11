// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract IronvaleMarginDesk is IContract {
    IERC20 private immutable asset;
    address private immutable administrator;
    address private currentOperator;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;

    constructor(address token_, address operator_) {
        if (token_ == address(0) || operator_ == address(0)) revert ZeroAddress();
        asset = IERC20(token_);
        administrator = msg.sender;
        currentOperator = operator_;
    }

    function token() external view override returns (address) { return address(asset); }
    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function position(address account) external view override returns (uint256, uint256) {
        return (collateral[account], debt[account]);
    }

    function setOperator(address next) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (next == address(0)) revert ZeroAddress();
        address previous = currentOperator;
        currentOperator = next;
        emit OperatorChanged(previous, next);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 received = pull(msg.sender, amount);
        collateral[msg.sender] += received;
        emit Deposited(msg.sender, amount, received);
    }

    function assignDebt(address account, uint256 amount) external override {
        if (msg.sender != currentOperator) revert Unauthorized();
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        debt[account] += amount;
        emit DebtAssigned(account, amount);
    }

    function liquidate(address account, uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 c = collateral[account];
        uint256 d = debt[account];
        if (d <= c) revert NotUndercollateralized();
        if (amount > c || amount > d) revert LimitExceeded();
        uint256 received = pull(msg.sender, amount);
        collateral[account] = c - received;
        debt[account] = d - received;
        if (!asset.transfer(msg.sender, received)) revert TransferFailed();
        emit Liquidated(account, msg.sender, amount, received);
    }

    function pull(address from, uint256 amount) private returns (uint256) {
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(from, address(this), amount)) revert TransferFailed();
        uint256 afterBalance = asset.balanceOf(address(this));
        if (afterBalance <= beforeBalance) revert InvalidReceipt();
        uint256 received = afterBalance - beforeBalance;
        if (received > amount) revert InvalidReceipt();
        return received;
    }
}
