// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error NotInitialized();
    error Unauthorized();
    error InvalidOperator();
    error InvalidAmount();
    error RequestExists();
    error NoRequest();
    error WrongVersion();

    event Initialized(address indexed operator, uint256 initialCount);
    event Migrated(address indexed previousOperator, address indexed newOperator);
    event IncreaseRequested(uint256 amount);
    event IncreaseExecuted(uint256 amount, uint256 resultingCount);

    function initialize(address operator_, uint256 initialCount) external;
    function initializeV2(address newOperator) external;
    function requestIncrease(uint256 amount) external;
    function executeIncrease() external;
    function operator() external view returns (address);
    function count() external view returns (uint256);
    function pendingIncrease() external view returns (uint256);
    function version() external view returns (uint256);
}
