// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidDeposit();
    error InvalidClaim();
    error ManagerRequired();
    event DepositRecorded(uint128 amount);
    event ClaimRecorded(uint8 indexed recipient, uint128 amount);
    function balances(uint8 recipient) external view returns (uint256);
    function totalDeposited() external view returns (uint256);
    function totalClaimed() external view returns (uint256);
    function recordDeposit(uint128 amount) external;
    function claim(uint8 recipient, uint128 amount) external;
}
