// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotInitialized();
    error Unauthorized();
    error ZeroManager();
    error EmptyBatch();
    error ZeroEntry();

    event Initialized(address indexed manager, uint256 startingCount);
    event EntryApplied(uint256 indexed index, uint256 amount);
    event BatchApplied(address indexed caller, uint256 entryCount, uint256 newCounter);
    event ManagerTransferred(address indexed previousManager, address indexed newManager);

    function initialize(address manager_, uint256 startingCount) external;
    function applyBatch(uint256[] calldata entries) external;
    function transferManager(address newManager) external;
    function manager() external view returns (address);
    function counter() external view returns (uint256);
    function batchesProcessed() external view returns (uint256);
    function initialized() external view returns (bool);
    function implementationVersion() external pure returns (uint256);
}
