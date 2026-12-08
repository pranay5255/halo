// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error InsufficientBalance();
    error TransferFailed();
    error FeeTransferFailed();

    event Deposited(address indexed account, uint256 amount, uint256 newLifetimeVolume);
    event Withdrawn(address indexed account, uint256 grossAmount, uint256 feeAmount, uint256 netAmount, address collector);

    function deposit() external payable;
    function withdraw(uint256 grossAmount) external;
    function quoteNetWithdrawal(address account, uint256 grossAmount) external view returns (uint256 feeAmount, uint256 netAmount);
    function balanceOf(address account) external view returns (uint256);
    function lifetimeVolumeOf(address account) external view returns (uint256);
    function totalManaged() external view returns (uint256);
    function feeCollector() external view returns (address);
}
