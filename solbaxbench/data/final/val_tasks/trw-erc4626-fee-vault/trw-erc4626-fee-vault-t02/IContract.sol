// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error ZeroShares();
    error ZeroPayout();
    error InsufficientShares();
    error TransferFailed();
    error FeeTooHigh();
    error NotFeeRecipient();
    error RequestNotFound();
    error RequestAlreadyExecuted();

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);
    event RedeemRequested(uint256 indexed requestId, address indexed account, uint256 shares, uint256 grossAssets, uint256 fee, uint256 netAssets);
    event RedeemExecuted(uint256 indexed requestId, address indexed account, uint256 assets);
    event FeesCollected(address indexed recipient, uint256 amount);

    function asset() external view returns (address);
    function feeRecipient() external view returns (address);
    function entryFeeBps() external view returns (uint256);
    function exitFeeBps() external view returns (uint256);
    function virtualOffset() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function accruedFees() external view returns (uint256);
    function pendingAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256 shares);
    function previewDeposit(uint256 assets) external view returns (uint256 shares, uint256 fee);
    function previewRedeem(uint256 shares) external view returns (uint256 grossAssets, uint256 fee, uint256 netAssets);
    function getRequest(uint256 requestId) external view returns (address account, uint256 shares, uint256 grossAssets, uint256 netAssets, bool executed);
    function deposit(uint256 assets) external returns (uint256 shares);
    function requestRedeem(uint256 shares) external returns (uint256 requestId);
    function executeRedeem(uint256 requestId) external returns (uint256 assets);
    function collectFees() external returns (uint256 amount);
}
