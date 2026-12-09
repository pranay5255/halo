// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotOwner();
    error NotEntryPoint();
    error ZeroValue();
    error ZeroLimit();
    error KeyAlreadyRegistered();
    error KeyNotRegistered();
    error KeyExpired();
    error KeyRevoked();
    error InvalidSignature();
    error SpendLimitExceeded();
    error InsufficientBalance();
    error RequestNotActive();
    error TransferFailed();

    event Funded(address indexed from, uint256 amount);
    event SessionKeyRegistered(address indexed key, uint256 spendLimit, uint64 expiry);
    event SessionKeyRevoked(address indexed key);
    event CallScheduled(uint256 indexed requestId, address indexed key, address target, uint256 value);
    event CallCancelled(uint256 indexed requestId);
    event CallExecuted(uint256 indexed requestId, address indexed key, address target, uint256 value);

    function owner() external view returns (address);
    function entryPoint() external view returns (address);
    function requestCount() external view returns (uint256);
    function keyInfo(address key) external view returns (uint256 spendLimit, uint256 spent, uint64 expiry, bool revoked, uint64 nonce);
    function pendingRequest(uint256 requestId) external view returns (address key, address target, uint256 value, bool active);
    function scheduleDigest(address key, address target, uint256 value) external view returns (bytes32);
    function fund() external payable;
    function registerSessionKey(address key, uint256 spendLimit, uint64 expiry) external;
    function revokeSessionKey(address key) external;
    function scheduleCall(address key, address target, uint256 value, uint8 v, bytes32 r, bytes32 s) external returns (uint256 requestId);
    function cancelCall(uint256 requestId) external;
    function executeCall(uint256 requestId) external;
}
