// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error RoleRequired();
    error InvalidRecord();
    error InvalidPayment();
    event CreditsPaid(address indexed member, uint128 amount);
    function poolCredits() external view returns (uint256);
    function unpaid(address member) external view returns (uint256);
    function paid(address member) external view returns (uint256);
    function fund(uint128 amount) external;
    function record(address member, uint128 amount) external;
    function pay(address member, uint128 amount) external;
}
