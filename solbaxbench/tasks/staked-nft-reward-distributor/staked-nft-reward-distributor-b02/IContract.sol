// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IERC721 {
    function transferFrom(address from, address to, uint256 id) external;
}

interface IContract {
    error InvalidConfig();
    error AlreadyStaked();
    error NotStaker();
    error PendingExists();
    error NoReward();
    error PaymentFailed();
    error NotActive();

    event Staked(address indexed staker, uint256 indexed id);
    event Requested(address indexed staker, uint256 indexed id, uint256 amount);
    event Paid(address indexed staker, uint256 indexed id, uint256 amount);
    event Unstaked(address indexed staker, uint256 indexed id);

    function stake(uint256 id) external;
    function request(uint256 id) external;
    function execute(uint256 id) external;
    function unstake(uint256 id) external;
    function position(uint256 id) external view returns (address staker, uint256 checkpoint, uint256 pending, bool active);
    function rate() external view returns (uint256);
}
