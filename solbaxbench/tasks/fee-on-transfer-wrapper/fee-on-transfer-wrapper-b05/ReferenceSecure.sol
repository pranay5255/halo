// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract MooringUnitVault is IContract {
    IERC20 private immutable token;
    address private immutable owner;
    address private manager;
    bool private open = true;
    bool private entered;
    uint256 private supply;
    mapping(address => uint256) private units;

    constructor(address asset_, address operator_) {
        if (asset_ == address(0) || operator_ == address(0)) revert InvalidAddress();
        token = IERC20(asset_);
        owner = msg.sender;
        manager = operator_;
    }

    function asset() external view override returns (address) { return address(token); }
    function admin() external view override returns (address) { return owner; }
    function operator() external view override returns (address) { return manager; }
    function depositsOpen() external view override returns (bool) { return open; }
    function totalUnits() external view override returns (uint256) { return supply; }
    function unitsOf(address account) external view override returns (uint256) { return units[account]; }

    function setOperator(address next) external override {
        if (msg.sender != owner) revert Unauthorized();
        if (next == address(0)) revert InvalidAddress();
        manager = next;
        emit OperatorSet(next);
    }

    function setDepositsOpen(bool value) external override {
        if (msg.sender != manager) revert Unauthorized();
        open = value;
        emit DepositsSet(value);
    }

    function deposit(uint256 amount) external override {
        if (entered) revert Busy();
        if (!open) revert DepositsClosed();
        if (amount == 0) revert InvalidAmount();
        entered = true;
        uint256 beforeBalance = token.balanceOf(address(this));
        if (supply != 0 && beforeBalance == 0) revert InvalidAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        uint256 received = token.balanceOf(address(this)) - beforeBalance;
        if (received == 0) revert InvalidAmount();
        uint256 minted = supply == 0 ? received : received * supply / beforeBalance;
        if (minted == 0) revert InvalidAmount();
        units[msg.sender] += minted;
        supply += minted;
        entered = false;
        emit Deposited(msg.sender, received, minted);
    }

    function redeem(uint256 assets) external override {
        if (entered) revert Busy();
        if (assets == 0) revert InvalidAmount();
        entered = true;
        uint256 held = token.balanceOf(address(this));
        if (assets > held || supply == 0) revert InvalidAmount();
        uint256 product = assets * supply;
        uint256 burned = product / held;
        if (product % held != 0) burned += 1;
        if (burned > units[msg.sender]) revert InsufficientUnits();
        units[msg.sender] -= burned;
        supply -= burned;
        if (!token.transfer(msg.sender, assets)) revert TransferFailed();
        entered = false;
        emit Redeemed(msg.sender, assets, burned);
    }
}
