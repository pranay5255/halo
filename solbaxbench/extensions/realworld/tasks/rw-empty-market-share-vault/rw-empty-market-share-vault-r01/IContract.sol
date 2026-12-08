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
    error PendingRequestExists();
    error NoPendingDeposit();
    error NoPendingRedeem();
    error TransferFailed();

    event DepositRequested(address indexed account, uint256 assets);
    event DepositExecuted(address indexed account, uint256 assets, uint256 shares);
    event RedeemRequested(address indexed account, uint256 shares);
    event RedeemExecuted(address indexed account, uint256 shares, uint256 assets);

    function asset() external view returns (address);
    function totalShares() external view returns (uint256);
    function totalAssets() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function pendingDepositOf(address account) external view returns (uint256);
    function pendingRedeemOf(address account) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function convertToAssets(uint256 shares) external view returns (uint256);
    function requestDeposit(uint256 assets) external;
    function executeDeposit() external returns (uint256 shares);
    function requestRedeem(uint256 shares) external;
    function executeRedeem() external returns (uint256 assets);
}
