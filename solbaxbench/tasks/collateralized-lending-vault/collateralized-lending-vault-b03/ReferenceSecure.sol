// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract AmberLadderVault is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant LTV_BPS = 8000;
    uint256 private constant TIER1_LIMIT = 1000;
    uint256 private constant TIER2_LIMIT = 10000;
    uint256 private constant TIER1_BPS = 0;
    uint256 private constant TIER2_BPS = 50;
    uint256 private constant TIER3_BPS = 100;
    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;

    constructor(address token_, address feed_) {
        token = IERC20(token_);
        feed = IPriceFeed(feed_);
    }

    function collateralToken() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return collateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return debt[account];
    }

    function feeBpsFor(address account) external view override returns (uint256) {
        return _feeBps(account);
    }

    function _feeBps(address account) internal view returns (uint256) {
        uint256 volume = debt[account];
        if (volume < TIER1_LIMIT) return TIER1_BPS;
        if (volume < TIER2_LIMIT) return TIER2_BPS;
        return TIER3_BPS;
    }

    function _price() internal view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > MAX_AGE) revert StalePrice();
        return uint256(answer);
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 price = _price();
        uint256 fee = amount * _feeBps(msg.sender) / 10000;
        uint256 maxDebt = collateral[msg.sender] * price / 1e18 * LTV_BPS / 10000;
        if (debt[msg.sender] + amount + fee > maxDebt) revert InsufficientCollateral();
        debt[msg.sender] += amount + fee;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, amount, fee);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }
}
