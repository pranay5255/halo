// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error AlreadyInitialized();
    error ZeroAddress();
    error ZeroDelay();
    error NotOwner();
    error PendingUpdateExists();
    error NoPendingUpdate();
    error DelayNotElapsed();

    event Initialized(address indexed owner, uint256 initialCounter, uint256 delaySeconds);
    event CounterUpdateRequested(address indexed requester, uint256 newCounter, uint256 readyAt);
    event CounterUpdateExecuted(address indexed executor, uint256 newCounter, uint256 version);
    event CounterUpdateCancelled(address indexed canceller);

    function initialize(address owner_, uint256 initialCounter, uint256 delaySeconds) external;
    function requestCounterUpdate(uint256 newCounter) external;
    function executeCounterUpdate() external;
    function cancelCounterUpdate() external;
    function counter() external view returns (uint256);
    function pendingCounter() external view returns (uint256);
    function pendingReadyAt() external view returns (uint256);
    function owner() external view returns (address);
    function delaySeconds() external view returns (uint256);
    function version() external view returns (uint256);
    function isInitialized() external view returns (bool);
}
