// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract RillMarginExchange is IContract {
    struct Position { uint256 collateral; uint128 debt; }
    mapping(address => Position) private positions;
    IERC20 private immutable collateralToken;
    IERC20 private immutable debtToken;
    IPriceFeed private immutable feed;

    constructor(address collateral_, address debt_, address feed_) {
        if (collateral_ == address(0) || debt_ == address(0) || feed_ == address(0) || collateral_ == debt_) revert InvalidAddress();
        collateralToken = IERC20(collateral_);
        debtToken = IERC20(debt_);
        feed = IPriceFeed(feed_);
    }

    function position(address account) external view override returns (uint256 collateral, uint128 debt) {
        Position storage p = positions[account];
        return (p.collateral, p.debt);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        positions[msg.sender].collateral += amount;
        if (!collateralToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Deposited(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        uint256 nextDebt = uint256(p.debt) + amount;
        if (nextDebt > type(uint128).max) revert DebtLimit();
        if (p.collateral * _price() / 1e18 < nextDebt * 2) revert InsufficientMargin();
        p.debt = uint128(nextDebt);
        if (!debtToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (amount > p.debt) revert ExcessRepayment();
        p.debt -= uint128(amount);
        if (!debtToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        emit Repaid(msg.sender, amount);
    }

    function withdraw(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (amount > p.collateral) revert InsufficientCollateral();
        uint256 remaining = p.collateral - amount;
        if (p.debt != 0 && remaining * _price() / 1e18 < uint256(p.debt) * 2) revert InsufficientMargin();
        p.collateral = remaining;
        if (!collateralToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit Withdrawn(msg.sender, amount);
    }

    function liquidate(address account) external override {
        Position storage p = positions[account];
        uint256 owed = p.debt;
        if (owed == 0) revert NotLiquidatable();
        uint256 rate = _price();
        if (p.collateral * rate / 1e18 >= owed) revert NotLiquidatable();
        uint256 paid = owed * 1e18 / rate;
        if (paid > p.collateral) paid = p.collateral;
        p.debt = 0;
        p.collateral -= paid;
        if (!debtToken.transferFrom(msg.sender, address(this), owed)) revert TransferFailed();
        if (!collateralToken.transfer(msg.sender, paid)) revert TransferFailed();
        emit Liquidated(account, msg.sender, owed, paid);
    }

    function _price() private view returns (uint256 rate) {
        rate = feed.price();
        if (rate == 0) revert InvalidPrice();
    }
}
