// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error InvalidOwners();
    error InvalidThreshold();
    error InvalidTarget();
    error NotOwner();
    error UnknownRequest();
    error AlreadyExecuted();
    error CallFailed();

    event Initialized(address indexed initializer, uint256 ownerCount, uint256 threshold);
    event Deposited(address indexed from, uint256 amount);
    event ExecutionRequested(uint256 indexed requestId, address indexed target, uint256 value, bytes data, address indexed requestedBy);
    event Executed(uint256 indexed requestId, address indexed target, uint256 value, bool success);

    struct PendingRequest {
        address target;
        uint256 value;
        bytes data;
        address requestedBy;
        bool executed;
    }

    function initialize(address[] calldata owners_, uint256 threshold_) external;
    function deposit() external payable;
    function isOwner(address account) external view returns (bool);
    function getOwners() external view returns (address[] memory);
    function threshold() external view returns (uint256);
    function pendingCount() external view returns (uint256);
    function pendingRequest(uint256 requestId) external view returns (PendingRequest memory);
    function requestExecution(address target, uint256 value, bytes calldata data) external returns (uint256 requestId);
    function executeRequest(uint256 requestId) external;
}
