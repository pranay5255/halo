// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error SaleInactive();
    error ShareOverflow();
    error TransferFailed();

    event Purchased(address indexed buyer, uint256 ethSpent, uint64 sharesMinted, uint256 rate);
    event Refunded(address indexed buyer, uint256 amount);

    function conversionRate() external view returns (uint256);
    function isActive() external view returns (bool);
    function totalShares() external view returns (uint64);
    function remainingShares() external view returns (uint64);
    function sharesOf(address account) external view returns (uint64);
    function saleEnd() external view returns (uint256);
    function buy() external payable;
}
