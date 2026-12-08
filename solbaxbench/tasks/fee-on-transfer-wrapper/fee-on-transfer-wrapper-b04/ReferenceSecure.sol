// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MarshOperatorWrapper is IContract {
    IERC20 private immutable asset;
    address private immutable administrator;
    address private currentOperator;
    mapping(address => uint256) private units;
    uint256 private supply;
    bool private entered;

    constructor(address token_, address operator_) {
        if (token_ == address(0) || operator_ == address(0)) revert ZeroAddress();
        asset = IERC20(token_);
        administrator = msg.sender;
        currentOperator = operator_;
    }

    function token() external view override returns (address) { return address(asset); }
    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return currentOperator; }
    function unitsOf(address account) external view override returns (uint256) { return units[account]; }
    function totalUnits() external view override returns (uint256) { return supply; }

    function setOperator(address newOperator) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (newOperator == address(0)) revert ZeroAddress();
        address old = currentOperator;
        currentOperator = newOperator;
        emit OperatorChanged(old, newOperator);
    }

    function wrapFor(address account, uint256 amount) external override {
        if (entered) revert Busy();
        if (msg.sender != currentOperator) revert Unauthorized();
        if (account == address(0)) revert ZeroAddress();
        if (amount == 0) revert ZeroAmount();
        entered = true;
        uint256 beforeBalance = asset.balanceOf(address(this));
        if (!asset.transferFrom(msg.sender, address(this), amount)) revert TokenTransferFailed();
        uint256 afterBalance = asset.balanceOf(address(this));
        if (afterBalance < beforeBalance) revert InvalidReceipt();
        uint256 received = afterBalance - beforeBalance;
        if (received == 0) revert InvalidReceipt();
        units[account] += received;
        supply += received;
        entered = false;
        emit Wrapped(msg.sender, account, amount, received);
    }

    function redeem(uint256 amount) external override {
        if (entered) revert Busy();
        if (amount == 0) revert ZeroAmount();
        if (units[msg.sender] < amount) revert InsufficientUnits();
        entered = true;
        units[msg.sender] -= amount;
        supply -= amount;
        if (!asset.transfer(msg.sender, amount)) revert TokenTransferFailed();
        entered = false;
        emit Redeemed(msg.sender, amount);
    }
}
