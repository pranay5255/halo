// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC721Token {
    function transferFrom(address from, address to, uint256 tokenId) external;
}

interface IContract {
    error InvalidConfig();
    error ZeroAmount();
    error AlreadyStaked();
    error NotStaker();
    error PendingReward();
    error NothingAccrued();
    error NoRequest();
    error InsufficientFunds();
    error PaymentFailed();

    event Funded(address indexed sender, uint256 amount);
    event Staked(address indexed staker, uint256 indexed id);
    event RewardRequested(address indexed staker, uint256 indexed id, uint256 amount);
    event RewardPaid(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);
    event RewardCancelled(address indexed staker, uint256 indexed id, uint256 amount);

    function fund() external payable;
    function stake(uint256 id) external;
    function requestReward(uint256 id) external;
    function executeReward(uint256 id) external;
    function cancelReward(uint256 id) external;
    function unstake(uint256 id) external;
    function stakeInfo(uint256 id) external view returns (address staker, uint256 timestamp, uint256 pending);
}
