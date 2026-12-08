// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotInitialized();
    error ZeroAmount();
    error ZeroAddress();
    error CapExceeded(uint256 attempted, uint256 cap);
    error InvalidOwners();
    error InvalidThreshold();
    error InvalidCap();
    error NotOwner();
    error InsufficientBalance();
    error TransferFailed();

    event Initialized(address indexed caller, uint256 ownerCount, uint256 threshold, uint256 cap);
    event Contributed(address indexed account, uint256 amount, uint256 total);
    event Released(address indexed to, uint256 amount);

    function initialize(address[] calldata owners_, uint256 threshold_, uint256 perAccountCap_) external;
    function contribute() external payable;
    function release(address payable to, uint256 amount) external;
    function isInitialized() external view returns (bool);
    function isOwner(address account) external view returns (bool);
    function getOwners() external view returns (address[] memory);
    function threshold() external view returns (uint256);
    function perAccountCap() external view returns (uint256);
    function contributedOf(address account) external view returns (uint256);
    function totalReceived() external view returns (uint256);
}
