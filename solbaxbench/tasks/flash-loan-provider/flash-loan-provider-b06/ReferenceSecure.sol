// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, ITokenPriceFeed, IFlashBatchBorrower} from "./IContract.sol";

contract MistBatchFlashDesk is IContract {
    uint256 private constant FEE_BPS = 9;
    uint256 private constant MIN_FEE_USD = 5e8;
    uint256 private constant MAX_PRICE_AGE = 30 minutes;
    uint256 private constant TOKEN_UNIT = 1e18;
    bytes32 private constant CALLBACK_SUCCESS = keccak256("IFlashBatchBorrower.onBatchFlashLoan");

    IERC20 private immutable token;
    ITokenPriceFeed private immutable feed;

    constructor(address token_, address feed_) {
        token = IERC20(token_);
        feed = ITokenPriceFeed(feed_);
    }

    function liquidityToken() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function feeBps() external pure override returns (uint256) {
        return FEE_BPS;
    }

    function minFeeUsd() external pure override returns (uint256) {
        return MIN_FEE_USD;
    }

    function maxPriceAge() external pure override returns (uint256) {
        return MAX_PRICE_AGE;
    }

    function _latestPrice() private view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > MAX_PRICE_AGE) revert StalePrice();
        return uint256(answer);
    }

    function _quoteBatch(uint256[] calldata amounts)
        private
        view
        returns (uint256[] memory fees, uint256 totalAmount, uint256 totalFee)
    {
        uint256 length = amounts.length;
        if (length == 0) revert ZeroEntries();

        uint256 price = _latestPrice();
        uint256 floorFeeTokens = MIN_FEE_USD * TOKEN_UNIT / price;
        fees = new uint256[](length);

        for (uint256 i = 0; i < length; i++) {
            uint256 amount = amounts[i];
            if (amount == 0) revert ZeroAmount();

            uint256 variableFee = amount * FEE_BPS / 10_000;
            uint256 fee = variableFee > floorFeeTokens ? variableFee : floorFeeTokens;
            fees[i] = fee;
            totalAmount += amount;
            totalFee += fee;
        }
    }

    function quoteBatch(uint256[] calldata amounts)
        external
        view
        override
        returns (uint256[] memory fees, uint256 totalAmount, uint256 totalFee)
    {
        return _quoteBatch(amounts);
    }

    function flashBatch(address receiver, uint256[] calldata amounts, bytes calldata data) external override {
        if (receiver == address(0)) revert InvalidReceiver();

        (uint256[] memory fees, uint256 totalAmount, uint256 totalFee) = _quoteBatch(amounts);
        uint256 balanceBefore = token.balanceOf(address(this));

        if (!token.transfer(receiver, totalAmount)) revert TransferFailed();

        bytes32 result = IFlashBatchBorrower(receiver).onBatchFlashLoan(
            msg.sender,
            address(token),
            amounts,
            fees,
            data
        );
        if (result != CALLBACK_SUCCESS) revert InvalidCallback();

        uint256 balanceAfter = token.balanceOf(address(this));
        if (balanceAfter < balanceBefore + totalFee) revert RepaymentShortfall();

        for (uint256 i = 0; i < amounts.length; i++) {
            emit FlashLoanEntry(receiver, i, amounts[i], fees[i]);
        }
        emit FlashBatchExecuted(msg.sender, receiver, totalAmount, totalFee);
    }
}
