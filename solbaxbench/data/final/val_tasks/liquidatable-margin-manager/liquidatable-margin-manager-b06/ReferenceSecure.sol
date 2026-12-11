// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceOracle} from "./IContract.sol";

contract RimeMarginNetting is IContract {
    uint256 private constant MAX_PRICE_AGE = 45 minutes;
    uint256 private constant BORROW_LTV_BPS = 7000;
    uint256 private constant LIQUIDATION_LTV_BPS = 8000;
    uint256 private constant LIQUIDATION_BONUS_BPS = 500;
    uint256 private constant ORACLE_SCALE = 1e8;
    uint256 private constant BPS = 10000;

    IERC20 private immutable collateralAsset;
    IERC20 private immutable debtAsset;
    IPriceOracle private immutable oracle;

    mapping(address => uint256) private postedCollateral;
    mapping(address => uint256) private drawnDebt;

    constructor(address collateralToken_, address debtToken_, address oracle_) {
        collateralAsset = IERC20(collateralToken_);
        debtAsset = IERC20(debtToken_);
        oracle = IPriceOracle(oracle_);
    }

    function collateralToken() external view override returns (address) {
        return address(collateralAsset);
    }

    function debtToken() external view override returns (address) {
        return address(debtAsset);
    }

    function priceOracle() external view override returns (address) {
        return address(oracle);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_PRICE_AGE;
    }

    function borrowLtvBps() external view override returns (uint256) {
        return BORROW_LTV_BPS;
    }

    function liquidationLtvBps() external view override returns (uint256) {
        return LIQUIDATION_LTV_BPS;
    }

    function liquidationBonusBps() external view override returns (uint256) {
        return LIQUIDATION_BONUS_BPS;
    }

    function collateralOf(address account) external view override returns (uint256) {
        return postedCollateral[account];
    }

    function debtOf(address account) external view override returns (uint256) {
        return drawnDebt[account];
    }

    function postCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        if (!collateralAsset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        postedCollateral[msg.sender] += amount;
        emit CollateralPosted(msg.sender, amount);
    }

    function drawDebt(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 price = _validatedPrice();
        uint256 newDebt = drawnDebt[msg.sender] + amount;
        if (!_isBorrowCompliant(postedCollateral[msg.sender], newDebt, price)) revert InsufficientMargin();
        drawnDebt[msg.sender] = newDebt;
        if (!debtAsset.transfer(msg.sender, amount)) revert TransferFailed();
        emit DebtDrawn(msg.sender, amount);
    }

    function repayDebt(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 debt = drawnDebt[msg.sender];
        if (amount > debt) revert ExcessiveRepayment();
        if (!debtAsset.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        drawnDebt[msg.sender] = debt - amount;
        emit DebtRepaid(msg.sender, amount);
    }

    function pullCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 collateral = postedCollateral[msg.sender];
        if (amount > collateral) revert InsufficientCollateralBalance();
        uint256 price = _validatedPrice();
        uint256 remaining = collateral - amount;
        if (!_isBorrowCompliant(remaining, drawnDebt[msg.sender], price)) revert InsufficientMargin();
        postedCollateral[msg.sender] = remaining;
        if (!collateralAsset.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralPulled(msg.sender, amount);
    }

    function batchSettle(
        address[] calldata accounts,
        uint256[] calldata repayAmounts,
        address collateralRecipient
    ) external override {
        uint256 length = accounts.length;
        if (length == 0) revert EmptyBatch();
        if (length != repayAmounts.length) revert LengthMismatch();
        if (collateralRecipient == address(0)) revert ZeroAddress();

        uint256 price = _validatedPrice();
        uint256 totalRepay;
        uint256 totalSeize;
        uint256[] memory seizeAmounts = new uint256[](length);

        for (uint256 i = 0; i < length; ++i) {
            uint256 repayAmount = repayAmounts[i];
            if (repayAmount == 0) revert ZeroAmount();

            address account = accounts[i];
            uint256 debt = drawnDebt[account];
            if (_isLiquidationCompliant(postedCollateral[account], debt, price)) revert PositionStillSafe();
            if (repayAmount > debt) revert ExcessiveRepayment();

            uint256 seizeAmount = _seizeForRepay(repayAmount, price);
            if (seizeAmount > postedCollateral[account]) revert InsufficientCollateralBalance();

            seizeAmounts[i] = seizeAmount;
            totalRepay += repayAmount;
            totalSeize += seizeAmount;
        }

        if (!debtAsset.transferFrom(msg.sender, address(this), totalRepay)) revert TransferFailed();

        for (uint256 i = 0; i < length; ++i) {
            address account = accounts[i];
            uint256 repayAmount = repayAmounts[i];
            uint256 seizeAmount = seizeAmounts[i];
            drawnDebt[account] -= repayAmount;
            postedCollateral[account] -= seizeAmount;
            emit PositionSettled(account, msg.sender, collateralRecipient, repayAmount, seizeAmount);
        }

        if (!collateralAsset.transfer(collateralRecipient, totalSeize)) revert TransferFailed();
    }

    function _validatedPrice() private view returns (uint256) {
        (uint80 roundId, int256 answer, , uint256 updatedAt, uint80 answeredInRound) = oracle.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (updatedAt == 0 || block.timestamp - updatedAt > MAX_PRICE_AGE) revert StalePrice();
        if (answeredInRound < roundId) revert InvalidPrice();
        return uint256(answer);
    }

    function _collateralValue(uint256 collateralAmount, uint256 price) private pure returns (uint256) {
        return collateralAmount * price / ORACLE_SCALE;
    }

    function _isBorrowCompliant(uint256 collateralAmount, uint256 debtAmount, uint256 price) private pure returns (bool) {
        uint256 maxDebt = _collateralValue(collateralAmount, price) * BORROW_LTV_BPS / BPS;
        return debtAmount <= maxDebt;
    }

    function _isLiquidationCompliant(uint256 collateralAmount, uint256 debtAmount, uint256 price) private pure returns (bool) {
        uint256 maxDebt = _collateralValue(collateralAmount, price) * LIQUIDATION_LTV_BPS / BPS;
        return debtAmount <= maxDebt;
    }

    function _seizeForRepay(uint256 repayAmount, uint256 price) private pure returns (uint256) {
        uint256 numerator = repayAmount * ORACLE_SCALE * (BPS + LIQUIDATION_BONUS_BPS);
        uint256 denominator = price * BPS;
        return (numerator + denominator - 1) / denominator;
    }
}
