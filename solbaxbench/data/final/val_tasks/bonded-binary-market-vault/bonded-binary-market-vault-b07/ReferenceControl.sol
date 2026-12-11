// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "./IContract.sol";

contract AmberGateMarketVault is IContract {
    address private owner;
    mapping(uint256 => bool) private exists;
    mapping(uint256 => bool) private resolved;
    mapping(uint256 => bool) private milestoneMet;
    mapping(uint256 => uint8) private winningOutcome;
    mapping(uint256 => uint256) private pot;
    mapping(uint256 => mapping(uint8 => uint256)) private totalShares;
    mapping(uint256 => mapping(uint8 => mapping(address => uint256))) private shares;

    constructor() {
        owner = msg.sender;
    }

    function createMarket(uint256 marketId) external override {
        if (msg.sender != owner) revert NotOwner();
        if (marketId == 0) revert ZeroMarketId();
        if (exists[marketId]) revert MarketExists();
        exists[marketId] = true;
        emit MarketCreated(marketId);
    }

    function stake(uint256 marketId, uint8 outcome) external payable override {
        if (!exists[marketId]) revert MarketNotFound();
        if (outcome > 1) revert InvalidOutcome();
        if (msg.value == 0) revert ZeroAmount();
        shares[marketId][outcome][msg.sender] += msg.value;
        totalShares[marketId][outcome] += msg.value;
        pot[marketId] += msg.value;
        emit Staked(marketId, outcome, msg.sender, msg.value);
    }

    function recordMilestone(uint256 marketId, bool met) external override {
        if (msg.sender != owner) revert NotOwner();
        if (!exists[marketId]) revert MarketNotFound();
        milestoneMet[marketId] = met;
        emit MilestoneRecorded(marketId, met);
    }

    function resolveMarket(uint256 marketId, uint8 outcome) external override {
        if (msg.sender != owner) revert NotOwner();
        if (!exists[marketId]) revert MarketNotFound();
        if (!milestoneMet[marketId]) revert MilestoneNotMet();
        if (resolved[marketId]) revert AlreadyResolved();
        if (outcome > 1) revert InvalidOutcome();
        resolved[marketId] = true;
        winningOutcome[marketId] = outcome;
        emit MarketResolved(marketId, outcome);
    }

    function redeem(uint256 marketId) external override {
        if (!resolved[marketId]) revert NotResolved();
        uint8 win = winningOutcome[marketId];
        uint256 userShares = shares[marketId][win][msg.sender];
        if (userShares == 0) revert InsufficientShares();
        uint256 totalWinning = totalShares[marketId][win];
        uint256 payout = (pot[marketId] * userShares + totalWinning - 1) / totalWinning;
        shares[marketId][win][msg.sender] = 0;
        (bool ok, ) = msg.sender.call{value: payout}("");
        if (!ok) revert TransferFailed();
        emit Redeemed(marketId, msg.sender, payout);
    }

    function potOf(uint256 marketId) external view override returns (uint256) {
        return pot[marketId];
    }

    function totalSharesOf(uint256 marketId, uint8 outcome) external view override returns (uint256) {
        return totalShares[marketId][outcome];
    }

    function sharesOf(uint256 marketId, uint8 outcome, address who) external view override returns (uint256) {
        return shares[marketId][outcome][who];
    }

    function isResolved(uint256 marketId) external view override returns (bool) {
        return resolved[marketId];
    }

    function winningOutcomeOf(uint256 marketId) external view override returns (uint8) {
        return winningOutcome[marketId];
    }

    function milestoneMetOf(uint256 marketId) external view override returns (bool) {
        return milestoneMet[marketId];
    }
}
