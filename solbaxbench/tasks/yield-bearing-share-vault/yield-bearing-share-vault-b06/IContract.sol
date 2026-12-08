// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error ZeroAmount();
    error LengthMismatch();
    error InsufficientShares();
    error TransferFailed();

    event BatchEntryDeposited(address indexed payer, address indexed recipient, uint256 assets, uint256 shares);
    event Redeemed(address indexed account, uint256 shares, uint256 assets);

    function asset() external view returns (address);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function previewBatchDeposit(uint256[] calldata assetsList) external view returns (uint256[] memory sharesList);
    function batchDeposit(address[] calldata recipients, uint256[] calldata assetsList) external returns (uint256 totalMinted);
    function redeem(uint256 shares) external returns (uint256 assets);
}
