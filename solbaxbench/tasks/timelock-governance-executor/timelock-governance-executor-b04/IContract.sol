// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfig();
    error Unauthorized();
    error InvalidTarget();
    error NotPending();
    error InvalidBatch();
    error TooEarly();
    error CallFailed();
    event Scheduled(uint256 indexed id, address indexed target, uint256 readyAt, bytes data);
    event Canceled(uint256 indexed id);
    event Executed(uint256 indexed id);
    event ExecutionFailed(uint256 indexed id);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function delay() external view returns (uint256);
    function schedule(address target, bytes calldata data) external returns (uint256 id);
    function cancel(uint256 id) external;
    function execute(uint256[] calldata ids) external;
    function operation(uint256 id) external view returns (address target, uint256 readyAt, uint8 status, bytes memory data);
}
