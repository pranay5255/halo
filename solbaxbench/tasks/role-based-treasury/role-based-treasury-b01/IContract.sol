// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error NotDisburser();
    error ZeroAmount();
    error InsufficientFunds();
    error TransferFailed();
    event Funded(address indexed from, uint256 amount);
    event DisburserUpdated(address indexed disburser);
    event Disbursed(address indexed to, uint256 amount);
    function admin() external view returns (address);
    function disburser() external view returns (address);
    function treasuryBalance() external view returns (uint256);
    function fund() external payable;
    function setDisburser(address account) external;
    function disburse(address payable to, uint256 amount) external;
}
