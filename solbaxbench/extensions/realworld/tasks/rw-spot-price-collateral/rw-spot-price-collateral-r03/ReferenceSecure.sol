// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, ISpotPriceOracle} from "./IContract.sol";

contract CobbleSpotLender is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant LTV_BPS = 8000;
    uint256 private constant PRICE_BAND_BPS = 2500;
    uint256 private constant TIER1_MIN = 1000e18;
    uint256 private constant TIER2_MIN = 10000e18;

    IERC20 private immutable cToken;
    IERC20 private immutable dToken;
    ISpotPriceOracle private immutable priceOracle;
    uint256 private lastPrice;
    mapping(address => uint256) private collateral;
    mapping(address => uint256) private debt;
    mapping(address => uint256) private lifetime;

    constructor(address collateralToken_, address debtToken_, address oracle_) {
        cToken = IERC20(collateralToken_);
        dToken = IERC20(debtToken_);
        priceOracle = ISpotPriceOracle(oracle_);
        (uint256 p, ) = priceOracle.latestPrice();
        lastPrice = p;
    }

    function collateralToken() external view override returns (address) {
        return address(cToken);
    }

    function debtToken() external view override returns (address) {
        return address(dToken);
    }

    function oracle() external view override returns (address) {
        return address(priceOracle);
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

    function lifetimeBorrowedOf(address account) external view override returns (uint256) {
        return lifetime[account];
    }

    function tierOf(address account) external view override returns (uint256) {
        uint256 l = lifetime[account];
        if (l >= TIER2_MIN) return 2;
        if (l >= TIER1_MIN) return 1;
        return 0;
    }

    function _feeBps(address account) internal view returns (uint256) {
        uint256 l = lifetime[account];
        if (l >= TIER2_MIN) return 100;
        if (l >= TIER1_MIN) return 50;
        return 0;
    }

    function _price() internal returns (uint256) {
        (uint256 price, uint256 updatedAt) = priceOracle.latestPrice();
        if (price == 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE) {
            revert StalePrice();
        }
        uint256 band = lastPrice * PRICE_BAND_BPS / 10000;
        if (price > lastPrice + band || lastPrice > price + band) revert PriceDeviation();
        lastPrice = price;
        return price;
    }

    function deposit(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!cToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        collateral[msg.sender] += amount;
        emit Deposited(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 price = _price();
        uint256 maxDebt = collateral[msg.sender] * price / 1e18 * LTV_BPS / 10000;
        uint256 fee = amount * _feeBps(msg.sender) / 10000;
        if (debt[msg.sender] + amount + fee > maxDebt) revert InsufficientCollateral();
        debt[msg.sender] += amount + fee;
        lifetime[msg.sender] += amount;
        if (!dToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit Borrowed(msg.sender, amount, fee);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (amount > debt[msg.sender]) revert ExcessiveRepayment();
        if (!dToken.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        debt[msg.sender] -= amount;
        emit Repaid(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 held = collateral[msg.sender];
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (debt[msg.sender] > 0) {
            uint256 price = _price();
            if (debt[msg.sender] > remaining * price / 1e18 * LTV_BPS / 10000) revert InsufficientCollateral();
        }
        collateral[msg.sender] = remaining;
        if (!cToken.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }
}
