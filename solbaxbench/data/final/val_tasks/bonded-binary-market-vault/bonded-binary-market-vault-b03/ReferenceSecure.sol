// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20, IPriceFeed} from "./IContract.sol";

contract TidalBinaryVault is IContract {
    uint256 private constant MAX_AGE = 1 hours;
    uint256 private constant TIER_ONE = 1000;
    uint256 private constant TIER_TWO = 10000;
    uint256 private constant FEE_MID_BPS = 25;
    uint256 private constant FEE_HIGH_BPS = 100;

    IERC20 private immutable token;
    IPriceFeed private immutable feed;
    address private immutable recipient;
    int256 private immutable threshold;
    bool private isSettled;
    uint8 private winner;
    uint256 private totalYes;
    uint256 private totalNo;
    uint256 private redeemed;
    mapping(address => uint256) private yesShares;
    mapping(address => uint256) private noShares;

    constructor(address asset_, address feed_, address recipient_, int256 strike_) {
        token = IERC20(asset_);
        feed = IPriceFeed(feed_);
        recipient = recipient_;
        threshold = strike_;
    }

    function asset() external view override returns (address) {
        return address(token);
    }

    function priceFeed() external view override returns (address) {
        return address(feed);
    }

    function feeRecipient() external view override returns (address) {
        return recipient;
    }

    function strike() external view override returns (int256) {
        return threshold;
    }

    function maxPriceAge() external view override returns (uint256) {
        return MAX_AGE;
    }

    function tierOneVolume() external view override returns (uint256) {
        return TIER_ONE;
    }

    function tierTwoVolume() external view override returns (uint256) {
        return TIER_TWO;
    }

    function settled() external view override returns (bool) {
        return isSettled;
    }

    function winningOutcome() external view override returns (uint8) {
        return winner;
    }

    function totalYesShares() external view override returns (uint256) {
        return totalYes;
    }

    function totalNoShares() external view override returns (uint256) {
        return totalNo;
    }

    function redeemedVolume() external view override returns (uint256) {
        return redeemed;
    }

    function yesSharesOf(address account) external view override returns (uint256) {
        return yesShares[account];
    }

    function noSharesOf(address account) external view override returns (uint256) {
        return noShares[account];
    }

    function feeBpsForVolume(uint256 volume) public view override returns (uint256) {
        if (volume < TIER_ONE) return 0;
        if (volume < TIER_TWO) return FEE_MID_BPS;
        return FEE_HIGH_BPS;
    }

    function mint(uint8 outcome, uint256 amount) external override {
        if (isSettled) revert AlreadySettled();
        if (outcome > 2) revert OutcomeOutOfRange();
        if (amount == 0) revert ZeroAmount();
        if (!token.transferFrom(msg.sender, address(this), amount)) revert TransferFailed();
        if (outcome == 1) {
            yesShares[msg.sender] += amount;
            totalYes += amount;
        } else {
            noShares[msg.sender] += amount;
            totalNo += amount;
        }
        emit Minted(msg.sender, outcome, amount);
    }

    function settle() external override {
        if (isSettled) revert AlreadySettled();
        (uint80 roundId, int256 answer, , uint256 updatedAt, uint80 answeredInRound) = feed.latestRoundData();
        if (answer <= 0 || answeredInRound < roundId || updatedAt == 0) revert InvalidPrice();
        if (block.timestamp - updatedAt > MAX_AGE) revert StalePrice();
        isSettled = true;
        winner = answer >= threshold ? 1 : 2;
        emit Settled(winner, answer, updatedAt);
    }

    function redeem(uint256 amount) external override {
        if (!isSettled) revert NotSettled();
        if (amount == 0) revert ZeroAmount();
        uint256 shares = winner == 1 ? yesShares[msg.sender] : noShares[msg.sender];
        if (amount > shares) revert InsufficientWinningShares();
        uint256 bps = feeBpsForVolume(redeemed + amount);
        uint256 fee = amount * bps / 10000;
        uint256 payout = amount - fee;
        if (winner == 1) {
            yesShares[msg.sender] -= amount;
            totalYes -= amount;
        } else {
            noShares[msg.sender] -= amount;
            totalNo -= amount;
        }
        redeemed += amount;
        if (!token.transfer(msg.sender, payout)) revert TransferFailed();
        if (fee > 0 && !token.transfer(recipient, fee)) revert TransferFailed();
        emit Redeemed(msg.sender, amount, fee);
    }
}
