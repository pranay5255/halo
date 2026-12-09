// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPerpPriceFeed} from "./IContract.sol";

contract SableFathomFundingEngine is IContract {
    uint256 private constant INDEX_SCALE = 1e18;
    uint256 private constant FUNDING_RATE = 1e12;
    uint256 private constant MAX_PRICE_AGE = 3600;
    uint256 private constant REQUEST_LIFETIME = 300;
    uint256 private constant INITIAL_MARGIN_BPS = 2000;
    uint256 private constant MAINTENANCE_BPS = 1000;
    uint256 private constant BPS = 10000;

    struct Position {
        uint256 collateral;
        uint256 size;
        int64 entryIndex;
    }

    struct LiquidationRequest {
        address trader;
        address liquidator;
        uint256 closeSize;
        uint256 positionSize;
        uint256 quotedPrice;
        uint256 collateralAtRequest;
        int64 fundingIndexAtRequest;
        uint64 createdAt;
        bool active;
    }

    IERC20 private immutable tokenContract;
    IPerpPriceFeed private immutable feedContract;
    uint64 private immutable closeFactor;
    int64 private cumulativeFunding;
    uint64 private lastFundingAt;
    mapping(address => Position) private positions;
    uint256 private totalOpenInterest;
    uint256 private requestCount;
    mapping(uint256 => LiquidationRequest) private requests;

    constructor(address token, address feed, uint64 closeFactorBps) {
        if (token == address(0) || feed == address(0)) revert ZeroAddress();
        if (closeFactorBps == 0 || closeFactorBps > 5000) revert InvalidCloseFactor();
        if (block.timestamp > uint256(type(uint64).max)) revert FundingRange();
        tokenContract = IERC20(token);
        feedContract = IPerpPriceFeed(feed);
        closeFactor = closeFactorBps;
        lastFundingAt = uint64(block.timestamp);
    }

    function collateralToken() external view override returns (address) {
        return address(tokenContract);
    }

    function priceFeed() external view override returns (address) {
        return address(feedContract);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_PRICE_AGE;
    }

    function requestLifetime() external view override returns (uint256) {
        return REQUEST_LIFETIME;
    }

    function initialMarginBps() external view override returns (uint256) {
        return INITIAL_MARGIN_BPS;
    }

    function maintenanceMarginBps() external view override returns (uint256) {
        return MAINTENANCE_BPS;
    }

    function fundingRatePerSecond() external view override returns (uint256) {
        return FUNDING_RATE;
    }

    function closeFactorBps() external view override returns (uint64) {
        return closeFactor;
    }

    function fundingIndex() external view override returns (int256) {
        return int256(cumulativeFunding);
    }

    function lastFundingUpdate() external view override returns (uint64) {
        return lastFundingAt;
    }

    function openInterest() external view override returns (uint256) {
        return totalOpenInterest;
    }

    function positionOf(address account)
        external
        view
        override
        returns (uint256 collateral, uint256 size, int256 entryFundingIndex)
    {
        Position storage p = positions[account];
        return (p.collateral, p.size, int256(p.entryIndex));
    }

    function liquidationRequest(uint256 requestId)
        external
        view
        override
        returns (
            address trader,
            address liquidator,
            uint256 closeSize,
            uint256 positionSize,
            uint256 quotedPrice,
            uint256 collateralAtRequest,
            int256 fundingIndexAtRequest,
            uint64 createdAt,
            bool active
        )
    {
        LiquidationRequest storage r = requests[requestId];
        return (
            r.trader,
            r.liquidator,
            r.closeSize,
            r.positionSize,
            r.quotedPrice,
            r.collateralAtRequest,
            int256(r.fundingIndexAtRequest),
            r.createdAt,
            r.active
        );
    }

    function syncFunding() external override {
        _accrueFunding();
    }

    function openPosition(uint256 collateralAmount, uint256 size) external override {
        if (collateralAmount == 0 || size == 0) revert ZeroAmount();
        if (positions[msg.sender].size != 0) revert PositionAlreadyOpen();
        uint256 price = _price();
        if (collateralAmount < _requiredMargin(size, price, INITIAL_MARGIN_BPS)) {
            revert InsufficientCollateral();
        }
        _accrueFunding();
        if (!tokenContract.transferFrom(msg.sender, address(this), collateralAmount)) {
            revert TransferFailed();
        }
        Position storage p = positions[msg.sender];
        p.collateral = collateralAmount;
        p.size = size;
        p.entryIndex = cumulativeFunding;
        totalOpenInterest += size;
        emit PositionOpened(msg.sender, collateralAmount, size, int256(cumulativeFunding));
    }

    function depositCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (p.size == 0) revert NoPosition();
        _accrueFunding();
        _settleFunding(msg.sender);
        if (!tokenContract.transferFrom(msg.sender, address(this), amount)) {
            revert TransferFailed();
        }
        p.collateral += amount;
        emit CollateralDeposited(msg.sender, amount, p.collateral);
    }

    function withdrawCollateral(uint256 amount) external override {
        if (amount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (p.size == 0) revert NoPosition();
        uint256 price = _price();
        _accrueFunding();
        _settleFunding(msg.sender);
        uint256 held = p.collateral;
        if (amount > held) revert InsufficientCollateral();
        uint256 remaining = held - amount;
        if (remaining < _requiredMargin(p.size, price, INITIAL_MARGIN_BPS)) {
            revert InsufficientCollateral();
        }
        p.collateral = remaining;
        if (!tokenContract.transfer(msg.sender, amount)) revert TransferFailed();
        emit CollateralWithdrawn(msg.sender, amount, remaining);
    }

    function requestLiquidation(address trader, uint256 closeSize)
        external
        override
        returns (uint256 requestId)
    {
        if (closeSize == 0) revert ZeroAmount();
        uint256 price = _price();
        Position storage p = positions[trader];
        if (p.size == 0) revert NoPosition();
        _accrueFunding();
        _settleFunding(trader);
        uint256 maxClose = p.size * uint256(closeFactor) / BPS;
        if (closeSize > maxClose) revert CloseFactorExceeded();
        if (p.collateral >= _requiredMargin(p.size, price, MAINTENANCE_BPS)) {
            revert PositionHealthy();
        }
        requestId = ++requestCount;
        requests[requestId] = LiquidationRequest({
            trader: trader,
            liquidator: msg.sender,
            closeSize: closeSize,
            positionSize: p.size,
            quotedPrice: price,
            collateralAtRequest: p.collateral,
            fundingIndexAtRequest: p.entryIndex,
            createdAt: uint64(block.timestamp),
            active: true
        });
        emit LiquidationRequested(
            requestId,
            msg.sender,
            trader,
            closeSize,
            price,
            p.collateral,
            int256(p.entryIndex)
        );
    }

    function executeLiquidation(uint256 requestId) external override {
        LiquidationRequest storage r = requests[requestId];
        if (!r.active) revert UnknownRequest();
        if (r.liquidator != msg.sender) revert NotRequester();
        if (block.timestamp > uint256(r.createdAt) + REQUEST_LIFETIME) revert RequestExpired();
        Position storage p = positions[r.trader];
        if (
            p.size != r.positionSize ||
            p.collateral != r.collateralAtRequest ||
            p.entryIndex != r.fundingIndexAtRequest
        ) {
            revert PositionChanged();
        }
        _accrueFunding();
        _settleFunding(r.trader);
        if (p.collateral >= _requiredMargin(p.size, r.quotedPrice, MAINTENANCE_BPS)) {
            revert PositionHealthy();
        }
        if (r.closeSize > p.size * uint256(closeFactor) / BPS) revert CloseFactorExceeded();
        uint256 seized = p.collateral * r.closeSize / p.size;
        uint256 remainingSize = p.size - r.closeSize;
        uint256 remainingCollateral = p.collateral - seized;
        p.size = remainingSize;
        p.collateral = remainingCollateral;
        totalOpenInterest -= r.closeSize;
        r.active = false;
        if (!tokenContract.transfer(msg.sender, seized)) revert TransferFailed();
        emit LiquidationExecuted(
            requestId,
            msg.sender,
            r.trader,
            r.closeSize,
            seized,
            remainingSize,
            remainingCollateral
        );
    }

    function _price() private view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feedContract.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (
            updatedAt == 0 ||
            updatedAt > block.timestamp ||
            block.timestamp - updatedAt > MAX_PRICE_AGE
        ) {
            revert StalePrice();
        }
        return uint256(answer);
    }

    function _accrueFunding() private {
        uint256 elapsed = block.timestamp - uint256(lastFundingAt);
        if (elapsed == 0) return;
        uint256 delta = elapsed * FUNDING_RATE;
        if (delta > uint256(int256(type(int64).max))) revert FundingRange();
        int256 widened = int256(cumulativeFunding) + int256(delta);
        if (widened > int256(type(int64).max)) revert FundingRange();
        cumulativeFunding = int64(widened);
        lastFundingAt = uint64(block.timestamp);
        emit FundingAdvanced(int256(cumulativeFunding), elapsed);
    }

    function _settleFunding(address trader) private {
        Position storage p = positions[trader];
        int256 delta = int256(cumulativeFunding) - int256(p.entryIndex);
        if (delta <= 0) return;
        uint256 due = p.size * uint256(delta) / INDEX_SCALE;
        uint256 charged = due;
        if (charged > p.collateral) charged = p.collateral;
        p.collateral -= charged;
        p.entryIndex = cumulativeFunding;
        emit FundingApplied(trader, charged, int256(cumulativeFunding));
    }

    function _requiredMargin(uint256 size, uint256 price, uint256 marginBps)
        private
        pure
        returns (uint256)
    {
        return size * price / INDEX_SCALE * marginBps / BPS;
    }
}
