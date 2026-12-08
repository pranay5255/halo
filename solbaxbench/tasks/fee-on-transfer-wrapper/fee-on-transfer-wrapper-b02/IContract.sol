// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error BadToken();
    error ZeroAmount();
    error PendingExists();
    error NoPending();
    error InsufficientUnits();
    error TransferFailed();
    error Busy();

    event DepositRequested(address indexed account, uint256 received);
    event DepositExecuted(address indexed account, uint256 received, uint256 units);
    event RedemptionRequested(address indexed account, uint256 amount, uint256 units);
    event RedemptionExecuted(address indexed account, uint256 amount);

    function token() external view returns (address);
    function requestDeposit(uint256 amount) external;
    function executeDeposit() external;
    function requestRedemption(uint256 amount) external;
    function executeRedemption() external;
    function balanceOf(address account) external view returns (uint256);
    function totalUnits() external view returns (uint256);
    function pendingDeposit(address account) external view returns (uint256);
    function pendingRedemption(address account) external view returns (uint256);
}
