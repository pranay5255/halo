// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IERC721 {
    function transferFrom(address from, address to, uint256 tokenId) external;
}

interface IContract {
    error EmptyArray();
    error NotTokenStaker(uint256 tokenId);
    error AlreadyStaked(uint256 tokenId);
    error ZeroAmount();
    error RewardTransferFailed();

    event Staked(address indexed staker, uint256 indexed tokenId);
    event Unstaked(address indexed staker, uint256 indexed tokenId, uint256 bankedReward);
    event RewardsClaimed(address indexed account, uint256 amount, uint256 tokenCount);
    event RewardFunding(address indexed funder, uint256 amount);

    function stakeBatch(uint256[] calldata tokenIds) external;
    function unstakeBatch(uint256[] calldata tokenIds) external;
    function claimBatch(uint256[] calldata tokenIds) external;
    function claimStoredRewards() external;
    function fundRewards(uint256 amount) external;
    function pendingRewards(address account, uint256[] calldata tokenIds) external view returns (uint256);
    function stakerOf(uint256 tokenId) external view returns (address);
    function accrualTimestamp(uint256 tokenId) external view returns (uint256);
    function storedClaimable(address account) external view returns (uint256);
    function totalStaked() external view returns (uint256);
    function rewardRatePerSecond() external view returns (uint256);
}
