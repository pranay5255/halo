// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientStake();
    error NoReward();
    error InsufficientReserve();
    error TransferFailed();
    error Busy();
    event OperatorSet(address indexed operator);
    event RateSet(uint256 rate);
    event Funded(address indexed operator, uint256 requested, uint256 received);
    event Staked(address indexed account, uint256 requested, uint256 received);
    event Withdrawn(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 amount);
    function token() external view returns (address);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function rate() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function rewardReserve() external view returns (uint256);
    function stakeOf(address account) external view returns (uint256);
    function earned(address account) external view returns (uint256);
    function setOperator(address next) external;
    function setRate(uint256 next) external;
    function fund(uint256 amount) external;
    function stake(uint256 amount) external;
    function withdraw(uint256 amount) external;
    function claim() external;
}
