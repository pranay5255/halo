// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAddress();
    error ZeroDelay();
    error NotAdmin();
    error NotOperator();
    error AlreadyScheduled();
    error NotScheduled();
    error TooEarly();
    error CallFailed();

    event OperatorChanged(address indexed account);
    event Scheduled(bytes32 indexed id, address indexed target, uint256 timestamp);
    event Cancelled(bytes32 indexed id);
    event Executed(bytes32 indexed id, address indexed target);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function delay() external view returns (uint256);
    function readyAt(bytes32 id) external view returns (uint256);
    function operationId(address target, bytes calldata data, bytes32 salt) external pure returns (bytes32);
    function setOperator(address account) external;
    function schedule(address target, bytes calldata data, bytes32 salt) external;
    function cancel(bytes32 id) external;
    function execute(address target, bytes calldata data, bytes32 salt) external;
}
