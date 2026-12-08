// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotOwner();
    error EmptyOwners();
    error BadThreshold();
    error BadTierSchedule();
    error ZeroAddress();
    error InsufficientBalance();
    error TransferFailed();

    event Initialized(address indexed caller, uint256 ownerCount, uint256 threshold);
    event Funded(address indexed from, uint256 amount);
    event Executed(address indexed caller, address indexed to, uint256 value, uint256 newTotalVolume);

    function initialize(
        address[] calldata owners_,
        uint256 threshold_,
        uint256[] calldata volumeThresholds_,
        uint256[] calldata feeBps_
    ) external;
    function fund() external payable;
    function execute(address to, uint256 value, bytes calldata data) external;
    function isOwner(address account) external view returns (bool);
    function ownerCount() external view returns (uint256);
    function threshold() external view returns (uint256);
    function getOwners() external view returns (address[] memory);
    function totalVolume() external view returns (uint256);
    function feeBpsForVolume(uint256 volume) external view returns (uint256);
    function quoteFee(uint256 amount) external view returns (uint256);
}
