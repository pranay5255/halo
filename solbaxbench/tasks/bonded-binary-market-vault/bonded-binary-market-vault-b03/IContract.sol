// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IPriceFeed {
    function latestRoundData() external view returns (uint80 roundId, int256 answer, uint256 startedAt, uint256 updatedAt, uint80 answeredInRound);
}

interface IContract {
    error ZeroAmount();
    error OutcomeOutOfRange();
    error AlreadySettled();
    error NotSettled();
    error InsufficientWinningShares();
    error StalePrice();
    error InvalidPrice();
    error TransferFailed();

    event Minted(address indexed account, uint8 outcome, uint256 amount);
    event Settled(uint8 outcome, int256 price, uint256 updatedAt);
    event Redeemed(address indexed account, uint256 amount, uint256 fee);

    function asset() external view returns (address);
    function priceFeed() external view returns (address);
    function feeRecipient() external view returns (address);
    function strike() external view returns (int256);
    function maxPriceAge() external view returns (uint256);
    function tierOneVolume() external view returns (uint256);
    function tierTwoVolume() external view returns (uint256);
    function settled() external view returns (bool);
    function winningOutcome() external view returns (uint8);
    function totalYesShares() external view returns (uint256);
    function totalNoShares() external view returns (uint256);
    function redeemedVolume() external view returns (uint256);
    function yesSharesOf(address account) external view returns (uint256);
    function noSharesOf(address account) external view returns (uint256);
    function feeBpsForVolume(uint256 volume) external view returns (uint256);
    function mint(uint8 outcome, uint256 amount) external;
    function settle() external;
    function redeem(uint256 amount) external;
}
