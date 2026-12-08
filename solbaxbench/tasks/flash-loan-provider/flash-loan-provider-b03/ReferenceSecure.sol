// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, INotionalPriceFeed, IFlashBorrower} from "./IContract.sol";

contract RidgeFlashLender is IContract {
    uint256 private constant MAX_AGE = 30 minutes;
    bytes32 private constant CALLBACK_SUCCESS = keccak256("IFlashBorrower.onFlashLoan");
    IERC20 private immutable token;
    INotionalPriceFeed private immutable feed;
    uint256 private fees;

    constructor(address token_, address feed_) {
        token = IERC20(token_);
        feed = INotionalPriceFeed(feed_);
    }

    function loanToken() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function availableLiquidity() external view override returns (uint256) {
        return token.balanceOf(address(this));
    }

    function collectedFees() external view override returns (uint256) {
        return fees;
    }

    function currentTierBps(uint256 amount) external view override returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        return _tierBps(amount);
    }

    function flashFee(uint256 amount) external view override returns (uint256) {
        if (amount == 0) revert ZeroAmount();
        uint256 bps = _tierBps(amount);
        return amount * bps / 10_000;
    }

    function flashLoan(address receiver, uint256 amount, bytes calldata data) external override {
        if (amount == 0) revert ZeroAmount();
        uint256 bps = _tierBps(amount);
        uint256 fee = amount * bps / 10_000;
        uint256 balanceBefore = token.balanceOf(address(this));

        if (!token.transfer(receiver, amount)) revert TransferFailed();

        bytes32 result = IFlashBorrower(receiver).onFlashLoan(msg.sender, address(token), amount, fee, data);
        if (result != CALLBACK_SUCCESS) revert BadCallback();

        uint256 balanceAfter = token.balanceOf(address(this));
        if (balanceAfter < balanceBefore + fee) revert InsufficientRepayment();

        fees += fee;
        emit FlashLoanExecuted(msg.sender, receiver, amount, fee, bps);
    }

    function _tierBps(uint256 amount) internal view returns (uint256) {
        uint256 price = _freshPrice();
        uint256 notionalValue = amount * price / 1e18;
        if (notionalValue < 1_000e18) {
            return 8;
        }
        if (notionalValue < 5_000e18) {
            return 5;
        }
        return 3;
    }

    function _freshPrice() internal view returns (uint256) {
        (, int256 answer, , uint256 updatedAt, ) = feed.latestRoundData();
        if (answer <= 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > MAX_AGE) revert StalePrice();
        return uint256(answer);
    }
}
