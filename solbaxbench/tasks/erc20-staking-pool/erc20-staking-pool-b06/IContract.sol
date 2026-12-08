// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error EmptyBatch();
    error ZeroAmount();
    error InvalidEntry();
    error InactiveEntry();
    error TokenTransferFailed();

    event BatchStaked(address indexed account, uint256 entryCount, uint256 totalAmount);
    event RewardsClaimed(address indexed account, uint256 rewardAmount);
    event BatchExited(address indexed account, uint256 entryCount, uint256 principalAmount, uint256 rewardAmount);

    function stakeBatch(uint256[] calldata amounts) external;
    function claimBatch(uint256[] calldata entryIds) external;
    function exitBatch(uint256[] calldata entryIds) external;
    function pendingReward(address account, uint256 entryId) external view returns (uint256);
    function entryCount(address account) external view returns (uint256);
    function getEntry(address account, uint256 entryId) external view returns (uint256 amount, uint256 startedAt, uint256 lastClaimedAt, bool active);
    function stakingToken() external view returns (address);
    function rewardRatePerSecond() external view returns (uint256);
}
