// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error RegistrarRequired();
    error OwnerRequired();
    error InvalidPosition();
    event Staked(uint8 indexed collectible);
    event RewardClaimed(uint8 indexed collectible, uint256 amount);
    event Unstaked(uint8 indexed collectible, uint256 amount);
    function epoch() external view returns (uint32);
    function ownerOf(uint8 collectible) external view returns (address);
    function active(uint8 collectible) external view returns (bool);
    function unlockEpoch(uint8 collectible) external view returns (uint256);
    function pending(uint8 collectible) external view returns (uint256);
    function register(uint8 collectible, address member, uint8 rate) external;
    function advance(uint32 next) external;
    function stake(uint8 collectible) external;
    function claim(uint8 collectible) external returns (uint256);
    function unstake(uint8 collectible) external returns (uint256);
}
