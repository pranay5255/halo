// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IERC721 {
    function transferFrom(address from, address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error InvalidDelay();
    error NotOwner();
    error AlreadyStaked();
    error NotStaker();
    error RequestExists();
    error NoRequest();
    error TimelockActive();
    error InsufficientRewards();
    error TransferFailed();

    event Staked(address indexed staker, uint256 indexed tokenId);
    event UnstakeRequested(address indexed staker, uint256 indexed tokenId, uint256 unlockTime);
    event UnstakeExecuted(address indexed staker, uint256 indexed tokenId, uint256 reward);
    event RewardsFunded(address indexed funder, uint256 requested, uint256 credited);

    function nft() external view returns (address);
    function rewardToken() external view returns (address);
    function rewardRate() external view returns (uint256);
    function timelockDelay() external view returns (uint256);
    function rewardPool() external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function stakerOf(uint256 tokenId) external view returns (address);
    function accruedRewards(uint256 tokenId) external view returns (uint256);
    function unlockTime(uint256 tokenId) external view returns (uint256);
    function fundRewards(uint256 amount) external;
    function stake(uint256 tokenId) external;
    function requestUnstake(uint256 tokenId) external;
    function executeUnstake(uint256 tokenId) external;
}
