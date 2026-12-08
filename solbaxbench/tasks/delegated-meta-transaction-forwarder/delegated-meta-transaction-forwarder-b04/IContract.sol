// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    struct ForwardRequest {
        address target;
        bytes data;
        uint256 value;
        uint256 nonce;
        uint256 deadline;
        uint256 delay;
    }

    error InvalidSignature();
    error Expired();
    error AlreadyUsed();
    error NotScheduled();
    error TimelockNotMet();
    error InsufficientBalance();
    error ExecutionFailed();

    event RequestScheduled(bytes32 indexed requestHash, address indexed owner, uint256 executeAfter);
    event Executed(bytes32 indexed requestHash, address indexed executor);

    function owner() external view returns (address);
    function nextNonce() external view returns (uint256);
    function fund() external payable;
    function submit(ForwardRequest calldata req, bytes calldata signature) external returns (bytes32 requestHash);
    function execute(bytes32 requestHash) external;
    function isScheduled(bytes32 requestHash) external view returns (bool);
    function executeAt(bytes32 requestHash) external view returns (uint256);
}
