// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error InsufficientShares();
    error TransferFailed();
    error UnknownRequest();
    error NotRequester();

    event DepositRequested(address indexed account, uint256 indexed requestId, uint256 assets);
    event DepositExecuted(address indexed account, uint256 indexed requestId, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 indexed requestId, uint256 shares);
    event RedeemExecuted(address indexed account, uint256 indexed requestId, uint256 shares, uint256 assets);

    function asset() external view returns (address);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
    function pendingDeposit(uint256 requestId) external view returns (address account, uint256 assets);
    function pendingRedeem(uint256 requestId) external view returns (address account, uint256 shares);
    function requestDeposit(uint256 assets) external returns (uint256 requestId);
    function executeDeposit(uint256 requestId) external returns (uint256 shares);
    function requestRedeem(uint256 shares) external returns (uint256 requestId);
    function executeRedeem(uint256 requestId) external returns (uint256 assets);
}
