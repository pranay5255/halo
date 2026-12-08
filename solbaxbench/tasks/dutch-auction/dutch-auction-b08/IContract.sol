// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPriceFeed {
    function latestRate() external view returns (uint256);
}

interface IContract {
    error ZeroLots();
    error InsufficientInventory(uint256 requested, uint256 remaining);
    error InsufficientPayment(uint256 required, uint256 provided);
    error ZeroRate();
    error RefundFailed();
    error InvalidDuration();
    error InvalidPrices();
    error ZeroInventory();

    event LotPurchased(address indexed buyer, uint256 lots, uint256 tokenValue, uint256 paid, uint256 refunded);

    function buy(uint256 lots) external payable;
    function currentPrice() external view returns (uint256);
    function remainingLots() external view returns (uint256);
    function lotsSold() external view returns (uint256);
    function priceFeed() external view returns (IPriceFeed);
}
