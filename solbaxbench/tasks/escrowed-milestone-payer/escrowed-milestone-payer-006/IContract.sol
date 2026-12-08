// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error RoleRequired();
    error InvalidProject();
    event AllocationApproved(uint8 indexed project);
    event AllocationCollected(uint8 indexed project, uint256 amount);
    function status(uint8 index) external view returns (uint8);
    function totalCollected() external view returns (uint256);
    function available(uint8 index) external view returns (uint256);
    function approve(uint8 index) external;
    function collect(uint8 index) external returns (uint256);
    function reviewer() external view returns (address);
    function setReviewer(address member) external;
}
