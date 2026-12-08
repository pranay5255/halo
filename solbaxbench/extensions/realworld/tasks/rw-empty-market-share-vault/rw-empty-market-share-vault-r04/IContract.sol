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
    error DelayNotElapsed();
    error NoPendingRequest();
    error RequestAlreadyPending();

    event Deposited(address indexed account, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 shares, uint256 unlockTime);
    event RedeemExecuted(address indexed account, uint256 shares, uint256 assets);
    event RedeemCancelled(address indexed account, uint256 shares);

    function asset() external view returns (address);
    function redeemDelay() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function pendingRedeem(address account) external view returns (uint256 shares, uint256 unlockTime);
    function convertToShares(uint256 assets) external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
    function deposit(uint256 assets) external returns (uint256 shares);
    function requestRedeem(uint256 shares) external returns (uint256 unlockTime);
    function cancelRedeem() external;
    function executeRedeem() external returns (uint256 assets);
}
