// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "./IContract.sol";

contract RavineMarginDesk is IContract {
    uint256 private constant PRICE_SCALE = 10_000;
    uint256 private constant MIN_COLLATERAL_BPS = 15_000;
    uint256 private constant LIQUIDATION_BPS = 12_000;

    IERC20 private immutable token;
    address private immutable deskOwner;
    uint256 private priceBps;

    struct Position {
        uint256 collateral;
        uint256 debt;
    }

    mapping(address => Position) private positions;
    mapping(address => uint32) private liquidatedVolume;

    constructor(address token_, uint256 initialPriceBps_) {
        if (initialPriceBps_ == 0) revert ZeroAmount();
        token = IERC20(token_);
        deskOwner = msg.sender;
        priceBps = initialPriceBps_;
    }

    function depositCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        positions[msg.sender].collateral += amount;
        emit CollateralDeposited(msg.sender, amount);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (amount > p.collateral) revert InsufficientCollateral();

        uint256 newCollateral = p.collateral - amount;
        if (!_isBorrowAllowed(newCollateral, p.debt)) revert DebtTooHigh();

        p.collateral = newCollateral;
        if (!token.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount);
    }

    function borrow(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        uint256 newDebt = p.debt + amount;
        if (!_isBorrowAllowed(p.collateral, newDebt)) revert DebtTooHigh();
        p.debt = newDebt;
        emit Borrowed(msg.sender, amount);
    }

    function repay(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (amount > p.debt) revert RepayExceedsDebt();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        p.debt -= amount;
        emit Repaid(msg.sender, amount);
    }

    function liquidate(address account, uint256 repayAmount) external override {
        if (repayAmount == 0) revert ZeroAmount();
        Position storage p = positions[account];
        if (_isLiquidationHealthy(p.collateral, p.debt)) revert PositionHealthy();
        if (repayAmount > p.debt) revert RepayExceedsDebt();

        uint256 bonusBps = _bonusBps(msg.sender);
        uint256 seizeAmount = _computeSeizeAmount(repayAmount, bonusBps);
        if (seizeAmount > p.collateral) {
            seizeAmount = p.collateral;
        }

        uint256 newCumulative = uint256(liquidatedVolume[msg.sender]) + repayAmount;
        if (newCumulative > type(uint32).max) revert VolumeOverflow();

        if (!token.transferFrom(msg.sender, address(this), repayAmount)) revert TransferFailed();

        p.debt -= repayAmount;
        p.collateral -= seizeAmount;
        liquidatedVolume[msg.sender] = uint32(newCumulative);

        if (!token.transfer(msg.sender, seizeAmount)) revert TransferFailed();

        emit Liquidated(msg.sender, account, repayAmount, seizeAmount, bonusBps, newCumulative);
    }

    function setCollateralPriceBps(uint256 newPriceBps) external override {
        if (msg.sender != deskOwner) revert Unauthorized();
        if (newPriceBps == 0) revert ZeroAmount();
        priceBps = newPriceBps;
        emit PriceUpdated(newPriceBps);
    }

    function positionOf(address account) external view override returns (uint256 collateral, uint256 debt) {
        Position storage p = positions[account];
        return (p.collateral, p.debt);
    }

    function cumulativeLiquidated(address account) external view override returns (uint256) {
        return uint256(liquidatedVolume[account]);
    }

    function quoteLiquidationBonusBps(address liquidator) external view override returns (uint256) {
        return _bonusBps(liquidator);
    }

    function collateralToken() external view override returns (address) {
        return address(token);
    }

    function owner() external view override returns (address) {
        return deskOwner;
    }

    function collateralPriceBps() external view override returns (uint256) {
        return priceBps;
    }

    function _isBorrowAllowed(uint256 collateral, uint256 debt) private view returns (bool) {
        if (debt == 0) return true;
        uint256 collateralValue = (collateral * priceBps) / PRICE_SCALE;
        return collateralValue * PRICE_SCALE >= debt * MIN_COLLATERAL_BPS;
    }

    function _isLiquidationHealthy(uint256 collateral, uint256 debt) private view returns (bool) {
        if (debt == 0) return true;
        uint256 collateralValue = (collateral * priceBps) / PRICE_SCALE;
        return collateralValue * PRICE_SCALE >= debt * LIQUIDATION_BPS;
    }

    function _bonusBps(address liquidator) private view returns (uint256) {
        uint256 volume = uint256(liquidatedVolume[liquidator]);
        if (volume < 1_000) return 1_200;
        if (volume < 5_000) return 800;
        return 500;
    }

    function _computeSeizeAmount(uint256 repayAmount, uint256 bonusBps) private view returns (uint256) {
        uint256 claimValue = (repayAmount * (PRICE_SCALE + bonusBps)) / PRICE_SCALE;
        return (claimValue * PRICE_SCALE + priceBps - 1) / priceBps;
    }
}
