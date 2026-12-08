// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdmin();
    error PendingChange();
    error InvalidVersion();
    error SameVersion();
    error NoPendingChange();
    error ZeroAmount();

    event Incremented(address indexed caller, uint256 amount, uint256 count, uint256 version);
    event VersionRequested(uint256 version);
    event VersionExecuted(uint256 previousVersion, uint256 newVersion);

    function admin() external view returns (address);
    function count() external view returns (uint256);
    function version() external view returns (uint256);
    function pendingVersion() external view returns (uint256);
    function increment(uint256 amount) external;
    function requestVersion(uint256 next) external;
    function executeVersion() external;
}
