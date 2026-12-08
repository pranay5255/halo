// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IPriceFeed {
    function latestPrice() external view returns (uint256);
}

interface IContract {
    error InvalidFeed();
    error ZeroAmount();
    error InvalidPrice();
    error ZeroOutput();
    error InsufficientCredit();
    error InsufficientLiquidity();
    error TransferFailed();

    event Deposited(address indexed account, uint256 ethAmount, uint256 units, uint256 price);
    event Redeemed(address indexed account, uint256 units, uint256 ethAmount, uint256 price);

    function depositQuote() external payable;
    function redeemQuote(uint256 units) external;
    function creditOf(address account) external view returns (uint256);
    function totalCredit() external view returns (uint256);
    function priceFeed() external view returns (address);
}
