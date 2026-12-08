// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroQuantity();
    error ExceedsInventory();
    error InsufficientPayment();
    error RefundFailed();
    error InvalidTier();

    event Bought(
        address indexed buyer,
        uint256 quantity,
        uint256 unitPrice,
        uint256 baseCost,
        uint256 fee,
        uint8 tier,
        uint256 refunded
    );

    function currentPrice() external view returns (uint256);
    function remainingInventory() external view returns (uint256);
    function cumulativeBought(address buyer) external view returns (uint256);
    function tierOf(address buyer) external view returns (uint8);
    function feeBpsForTier(uint8 tier) external view returns (uint256);
    function quote(address buyer, uint256 quantity) external view returns (uint256 unitPrice, uint256 baseCost, uint256 fee, uint256 totalDue);
    function buy(uint256 quantity) external payable;
}
