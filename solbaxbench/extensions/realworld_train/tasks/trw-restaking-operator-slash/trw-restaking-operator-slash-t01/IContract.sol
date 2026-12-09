// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error ZeroAddress();
    error CapExceeded(uint256 limit);
    error InsufficientShares();
    error OnlyOperator();
    error SlashExceedsStake();
    error TransferFailed();

    event Delegated(address indexed account, uint256 assets, uint256 shares);
    event Withdrawn(address indexed account, uint256 shares, uint256 assets);
    event Slashed(address indexed caller, uint256 assets, uint256 remainingStake);

    function operatorAddress() external view returns (address);
    function accountCap() external view returns (uint256);
    function totalShares() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function contributionOf(address account) external view returns (uint256);
    function convertToShares(uint256 assets) external view returns (uint256);
    function delegateStake() external payable returns (uint256 shares);
    function withdraw(uint256 shareAmount) external returns (uint256 assets);
    function slash(uint256 amount) external;
}
