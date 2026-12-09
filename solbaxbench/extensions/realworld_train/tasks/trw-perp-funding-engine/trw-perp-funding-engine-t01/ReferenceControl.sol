// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract FjordPerpEngine is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant INIT_MARGIN_BPS = 2000;
    uint256 private constant MAINT_MARGIN_BPS = 1000;
    uint256 private constant CLOSE_FACTOR_BPS = 5000;
    uint256 private constant BOUNTY_BPS = 500;
    uint256 private constant FUNDING_CAP_BPS = 5000;

    struct Position {
        int256 size;
        uint256 collateral;
        int256 entryFundingIndex;
        uint256 entryPrice;
    }

    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    uint256 private immutable rate;
    int256 private fundingIdx;
    uint256 private lastAccrualBlock;
    mapping(address => Position) private positions;

    constructor(address token_, address feed_, uint256 fundingPerBlock_) {
        token = IERC20(token_);
        feed = IPriceFeed(feed_);
        rate = fundingPerBlock_;
        lastAccrualBlock = block.number;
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

    function fundingPerBlock() external view override returns (uint256) {
        return rate;
    }

    function fundingIndex() external view override returns (int256) {
        return fundingIdx;
    }

    function positionOf(address account)
        external
        view
        override
        returns (int256 size, uint256 collateral, int256 entryFundingIndex, uint256 entryPrice)
    {
        Position storage p = positions[account];
        return (p.size, p.collateral, p.entryFundingIndex, p.entryPrice);
    }

    function _abs(int256 x) private pure returns (uint256) {
        return x < 0 ? uint256(-x) : uint256(x);
    }

    function _accrue() private {
        uint256 elapsed = block.number - lastAccrualBlock;
        if (elapsed > 0) {
            fundingIdx += int256(rate * elapsed);
            lastAccrualBlock = block.number;
        }
    }

    function _price() private view returns (uint256) {
        (int256 price, uint256 updatedAt) = feed.latestPrice();
        if (price <= 0) revert InvalidPrice();
        if (updatedAt == 0 || updatedAt > block.timestamp || block.timestamp - updatedAt > MAX_AGE) {
            revert StalePrice();
        }
        return uint256(price);
    }

    function _markPrice() private view returns (uint256) {
        (int256 price, ) = feed.latestPrice();
        if (price <= 0) revert InvalidPrice();
        return uint256(price);
    }

    function _settle(address account, Position storage p) private {
        int256 delta = fundingIdx - p.entryFundingIndex;
        if (delta == 0) return;
        int256 payment = p.size * delta / 1e18;
        p.entryFundingIndex = fundingIdx;
        if (payment > 0) {
            uint256 cap = p.collateral * FUNDING_CAP_BPS / 10000;
            uint256 debit = uint256(payment);
            bool capped = false;
            if (debit > cap) {
                debit = cap;
                capped = true;
            }
            p.collateral -= debit;
            emit FundingSettled(account, int256(debit), capped);
        } else if (payment < 0) {
            p.collateral += uint256(-payment);
            emit FundingSettled(account, payment, false);
        }
    }

    function open(int256 size, uint256 collateralAmount) external override {
        if (size == 0 || collateralAmount == 0) revert ZeroAmount();
        Position storage p = positions[msg.sender];
        if (p.size != 0) revert PositionExists();
        _accrue();
        uint256 price = _price();
        uint256 notional = _abs(size) * price / 1e18;
        if (collateralAmount < notional * INIT_MARGIN_BPS / 10000) revert InsufficientMargin();
        if (!token.transferFrom(msg.sender, address(this), collateralAmount)) revert TransferFailed();
        p.size = size;
        p.collateral = collateralAmount;
        p.entryFundingIndex = fundingIdx;
        p.entryPrice = price;
        emit PositionOpened(msg.sender, size, collateralAmount);
    }

    function settleFunding() external override {
        Position storage p = positions[msg.sender];
        if (p.size == 0) revert NoPosition();
        _accrue();
        _settle(msg.sender, p);
    }

    function closePosition() external override {
        Position storage p = positions[msg.sender];
        if (p.size == 0) revert NoPosition();
        _accrue();
        _settle(msg.sender, p);
        uint256 price = _price();
        int256 size = p.size;
        int256 pnl = size * (int256(price) - int256(p.entryPrice)) / 1e18;
        int256 equity = int256(p.collateral) + pnl;
        if (equity < 0) equity = 0;
        uint256 returnedCollateral = uint256(equity);
        delete positions[msg.sender];
        if (returnedCollateral > 0) {
            if (!token.transfer(msg.sender, returnedCollateral)) revert TransferFailed();
        }
        emit PositionClosed(msg.sender, size, returnedCollateral);
    }

    function liquidate(address account) external override {
        Position storage p = positions[account];
        if (p.size == 0) revert NoPosition();
        _accrue();
        _settle(account, p);
        uint256 price = _markPrice();
        int256 pnl = p.size * (int256(price) - int256(p.entryPrice)) / 1e18;
        int256 equity = int256(p.collateral) + pnl;
        if (equity >= 0 && uint256(equity) >= _abs(p.size) * price / 1e18 * MAINT_MARGIN_BPS / 10000) {
            revert NotLiquidatable();
        }
        int256 closedSize = p.size * int256(CLOSE_FACTOR_BPS) / 10000;
        uint256 bounty = _abs(closedSize) * price / 1e18 * BOUNTY_BPS / 10000;
        int256 realized = closedSize * (int256(price) - int256(p.entryPrice)) / 1e18;
        int256 newCollateral = int256(p.collateral) + realized;
        if (newCollateral < 0) newCollateral = 0;
        if (bounty > uint256(newCollateral)) bounty = uint256(newCollateral);
        p.collateral = uint256(newCollateral) - bounty;
        p.size -= closedSize;
        if (bounty > 0) {
            if (!token.transfer(msg.sender, bounty)) revert TransferFailed();
        }
        if (p.size == 0) {
            uint256 rest = p.collateral;
            delete positions[account];
            if (rest > 0) {
                if (!token.transfer(account, rest)) revert TransferFailed();
            }
        }
        emit Liquidated(account, msg.sender, closedSize, bounty);
    }
}
