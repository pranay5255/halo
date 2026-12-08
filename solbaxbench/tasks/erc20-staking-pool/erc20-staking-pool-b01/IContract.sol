// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error ZeroAmount();
    error CapExceeded();
    error InsufficientStake();
    error TransferFailed();
    error NoRewards();

    event Staked(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event RewardClaimed(address indexed account, uint256 amount);
    event AccountCapUpdated(address indexed account, uint256 cap);
    event DefaultCapUpdated(uint256 cap);
    event RewardRateUpdated(uint256 rate);

    function admin() external view returns (address);
    function stakingToken() external view returns (address);
    function defaultCap() external view returns (uint256);
    function rewardRate() external view returns (uint256);
    function lastUpdate() external view returns (uint256);
    function accRewardPerShare() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function staked(address account) external view returns (uint256);
    function accountCap(address account) external view returns (uint256);
    function pendingRewards(address account) external view returns (uint256);
    function setAccountCap(address account, uint256 cap) external;
    function setDefaultCap(uint256 cap) external;
    function setRewardRate(uint256 rate) external;
    function stake(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function claim() external;
}
