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

    event Deposited(address indexed account, uint256 assets, uint256 fee, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 grossAssets, uint256 fee, uint256 assetsOut);

    function asset() external view returns (address);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function depositFeeBps(uint256 assets) external pure returns (uint256);
    function redeemFeeBps(uint256 grossAssets) external pure returns (uint256);
    function previewDeposit(uint256 assets) external view returns (uint256 shares, uint256 fee);
    function previewRedeem(uint256 shares) external view returns (uint256 assetsOut, uint256 fee);
    function deposit(uint256 assets) external returns (uint256 shares);
    function redeem(uint256 shares) external returns (uint256 assetsOut);
}
