// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientStake();
    error InsufficientRewards();
    error TransferFailed();
    event OperatorSet(address indexed account);
    event RateSet(uint256 newRate);
    event Staked(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, uint256 amount);
    event RewardsFunded(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 amount);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function token() external view returns (address);
    function rate() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function rewardReserve() external view returns (uint256);
    function stakeOf(address account) external view returns (uint256);
    function earned(address account) external view returns (uint256);
    function setOperator(address account) external;
    function setRate(uint256 newRate) external;
    function stake(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function fundRewards(uint256 amount) external;
    function claim() external;
}
