// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAmount();
    event DepositRecorded(address indexed recipient, uint64 amount, uint256 shares);
    event RedemptionRecorded(address indexed owner, uint64 shares, uint256 gross, uint256 fee);
    function assetBalance() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function sharesOf(address member) external view returns (uint256);
    function deposit(uint64 amount, address recipient) external returns (uint256);
    function redeem(uint64 shares) external returns (uint256);
    function creditYield(uint64 amount) external;
    event YieldRecorded(uint64 amount);
}
