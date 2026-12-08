// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroQuantity();
    error SoldOut();
    error ExceedsAccountCap(uint256 cap, uint256 attempted);
    error InsufficientPayment(uint256 required, uint256 provided);
    error RefundFailed();

    event Purchased(address indexed buyer, uint256 quantity, uint256 unitPrice, uint256 refunded);

    function buy(uint256 quantity) external payable;
    function currentPrice() external view returns (uint256);
    function remaining() external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function purchasedOf(address account) external view returns (uint256);
    function totalContributed() external view returns (uint256);
    function accountCap() external view returns (uint256);
    function startPrice() external view returns (uint256);
    function endPrice() external view returns (uint256);
    function auctionStart() external view returns (uint256);
    function auctionDuration() external view returns (uint256);
}
