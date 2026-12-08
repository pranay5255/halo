// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidToken();
    error ZeroAmount();
    error TransferFailed();
    error PendingExit();
    error InsufficientStake();
    error NoExit();
    error NotReady();

    event Staked(address indexed account, uint256 amount);
    event ExitRequested(address indexed account, uint256 amount, uint256 readyAt);
    event ExitExecuted(address indexed account, uint256 amount);
    event RewardClaimed(address indexed account, uint256 amount);

    function stake(uint256 amount) external;
    function requestExit(uint256 amount) external;
    function executeExit() external;
    function claimReward() external;
    function stakeOf(address account) external view returns (uint256);
    function exitOf(address account) external view returns (uint256 amount, uint256 readyAt);
    function rewardOf(address account) external view returns (uint256);
    function token() external view returns (address);
}
