// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC721 {
    function transferFrom(address from, address to, uint256 tokenId) external;
}

interface IContract {
    error NotManager();
    error ZeroValue();
    error ZeroAddress();
    error NoActiveStake();
    error AlreadyStaked();
    error NotTokenOwner();
    error LengthZero();
    error TransferFailed();

    event Staked(address indexed account, uint256 indexed tokenId);
    event Unstaked(address indexed account, uint256 indexed tokenId);
    event RewardsFunded(address indexed manager, uint256 amount);
    event Claimed(address indexed account, address indexed recipient, uint256 grossReward, uint256 feeAmount, uint256 paidAmount);
    event DeferredCredit(address indexed account, address indexed recipient, uint256 amount);
    event FeesCollected(address indexed recipient, uint256 amount);

    function nft() external view returns (IERC721);
    function manager() external view returns (address);
    function stake(uint256 tokenId) external;
    function stakeBatch(uint256[] calldata tokenIds) external;
    function fundRewards() external payable;
    function claim(address payable recipient) external;
    function exitAndCollect(uint256[] calldata tokenIds, address payable recipient) external;
    function withdrawDeferred(address payable recipient) external;
    function collectFees(address payable recipient) external;
    function previewClaim(address account) external view returns (uint256 grossReward, uint256 feeAmount, uint256 netPayout, uint256 deferredAmount);
    function stakedBalanceOf(address account) external view returns (uint256);
    function stakerOf(uint256 tokenId) external view returns (address);
    function pendingManagerFees() external view returns (uint256);
}
