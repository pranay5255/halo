// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotGovernor();
    error AlreadyPending();
    error NoPending();
    error TooEarly();

    event Requested(uint256 value, uint256 readyAt);
    event Cancelled(uint256 value);
    event Executed(uint256 value);

    function governor() external view returns (address);
    function delay() external pure returns (uint256);
    function setting() external view returns (uint256);
    function pending() external view returns (bool exists, uint256 value, uint256 readyAt);
    function request(uint256 value) external;
    function cancel() external;
    function execute() external;
}
