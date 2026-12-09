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
    error TransferFailed();
    error NotOperator();
    error InsufficientShares();
    error ExitAlreadyQueued();
    error NoExitQueued();
    error SlashAlreadyPending();
    error NoPendingSlash();
    error InvalidSlash();
    error NoCommission();

    event Delegated(address indexed delegator, uint256 assets, uint256 shares);
    event ExitQueued(address indexed delegator, uint256 shares);
    event ExitClaimed(address indexed delegator, uint256 shares, uint256 assets);
    event SlashReported(address indexed operator, uint256 assets, uint256 effectiveStake);
    event SlashApplied(address indexed sink, uint256 assets, uint256 remainingStake);
    event RewardsSettled(address indexed operator, uint256 rewards, uint256 commission, uint256 netRewards, uint256 bps);
    event CommissionClaimed(address indexed operator, uint256 assets);

    function asset() external view returns (address);
    function operator() external view returns (address);
    function slashSink() external view returns (address);
    function totalShares() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function effectiveStake() external view returns (uint256);
    function pendingSlash() external view returns (uint256);
    function accruedCommission() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function queuedExit(address account) external view returns (uint256);
    function commissionBps() external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function previewExit(uint256 shares) external view returns (uint256);
    function delegate(uint256 assets) external returns (uint256 shares);
    function requestExit(uint256 shares) external;
    function claimExit() external returns (uint256 assets);
    function reportSlash(uint256 assets) external;
    function applySlash() external;
    function settleRewards(uint256 rewards) external returns (uint256 commission, uint256 netRewards);
    function claimCommission() external returns (uint256 assets);
}
