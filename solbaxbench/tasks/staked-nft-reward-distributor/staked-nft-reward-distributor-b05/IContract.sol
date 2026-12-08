// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface ICollectibleToken {
    function transferFrom(address from, address to, uint256 id) external;
}

interface IContract {
    error BadAddress();
    error Unauthorized();
    error ZeroAmount();
    error AlreadyStaked();
    error NotStaked();
    error InsufficientBudget();
    error RewardPending();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event Funded(uint256 amount);
    event Staked(address indexed staker, uint256 indexed id);
    event Allocated(uint256 indexed id, uint256 amount);
    event Claimed(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function collection() external view returns (address);
    function budget() external view returns (uint256);
    function stakerOf(uint256 id) external view returns (address);
    function rewardOf(uint256 id) external view returns (uint256);
    function setOperator(address next) external;
    function fund() external payable;
    function stake(uint256 id) external;
    function allocate(uint256 id, uint256 amount) external;
    function claim(uint256 id) external;
    function unstake(uint256 id) external;
}
