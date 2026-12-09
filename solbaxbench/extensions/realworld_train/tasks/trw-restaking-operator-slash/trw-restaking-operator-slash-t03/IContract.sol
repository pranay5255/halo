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
    error InsufficientShares();
    error NotOperator();
    error SlashTooLarge();
    error UnknownSlash();
    error UnknownExit();
    error ExitAlreadySettled();
    error InsufficientCommission();
    error TransferFailed();

    event Delegated(address indexed account, uint256 assets, uint256 shares);
    event ExitQueued(uint256 indexed exitId, address indexed account, uint256 shares);
    event ExitSettled(
        uint256 indexed exitId,
        address indexed account,
        uint256 shares,
        uint256 grossAssets,
        uint256 feeAssets,
        uint256 netAssets
    );
    event Slashed(uint256 indexed slashId, uint256 assets, uint256 stakeAfter);
    event CommissionClaimed(address indexed account, uint256 assets);

    function asset() external view returns (address);
    function operator() external view returns (address);
    function slashRecipient() external view returns (address);
    function isOperator(address account) external view returns (bool);
    function totalShares() external view returns (uint256);
    function totalStake() external view returns (uint256);
    function queuedShares() external view returns (uint256);
    function commission() external view returns (uint256);
    function lifetimeVolume(address account) external view returns (uint256);
    function feeBps(address account) external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function convertToAssets(uint256 shareAmount) external view returns (uint256);
    function slashCount() external view returns (uint256);
    function slashAt(uint256 slashId) external view returns (uint256 assets, uint256 stakeAfter);
    function exitCount() external view returns (uint256);
    function getExit(uint256 exitId) external view returns (address account, uint256 shareAmount, bool settled);
    function delegate(uint256 assets) external returns (uint256 shares);
    function requestExit(uint256 shareAmount) external returns (uint256 exitId);
    function settleExit(uint256 exitId) external returns (uint256 netAssets);
    function reportSlash(uint256 assets) external;
    function claimCommission(uint256 assets) external;
}
