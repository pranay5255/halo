// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error ZeroMarketId();
    error MarketExists();
    error MarketNotFound();
    error InvalidOutcome();
    error ZeroAmount();
    error MilestoneNotMet();
    error AlreadyResolved();
    error NotResolved();
    error InsufficientShares();
    error TransferFailed();

    event MarketCreated(uint256 indexed marketId);
    event Staked(uint256 indexed marketId, uint8 indexed outcome, address indexed who, uint256 amount);
    event MilestoneRecorded(uint256 indexed marketId, bool met);
    event MarketResolved(uint256 indexed marketId, uint8 outcome);
    event Redeemed(uint256 indexed marketId, address indexed who, uint256 payout);

    function createMarket(uint256 marketId) external;
    function stake(uint256 marketId, uint8 outcome) external payable;
    function recordMilestone(uint256 marketId, bool met) external;
    function resolveMarket(uint256 marketId, uint8 outcome) external;
    function redeem(uint256 marketId) external;
    function potOf(uint256 marketId) external view returns (uint256);
    function totalSharesOf(uint256 marketId, uint8 outcome) external view returns (uint256);
    function sharesOf(uint256 marketId, uint8 outcome, address who) external view returns (uint256);
    function isResolved(uint256 marketId) external view returns (bool);
    function winningOutcomeOf(uint256 marketId) external view returns (uint8);
    function milestoneMetOf(uint256 marketId) external view returns (bool);
}
