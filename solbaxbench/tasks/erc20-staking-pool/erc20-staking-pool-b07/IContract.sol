// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfiguration();
    error ZeroAmount();
    error InsufficientStake();
    error TransferFailed();
    error InvalidPrice();
    error Busy();

    event Staked(address indexed account, uint256 amount);
    event Unstaked(address indexed account, uint256 amount);
    event Claimed(address indexed account, uint256 units, uint256 price, uint256 payout);

    function stake(uint256 amount) external;
    function unstake(uint256 amount) external;
    function claim() external;
    function stakeOf(address account) external view returns (uint256);
    function pendingUnits(address account) external view returns (uint256);
    function totalStaked() external view returns (uint256);
}
