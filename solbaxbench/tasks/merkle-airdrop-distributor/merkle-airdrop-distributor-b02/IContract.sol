// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidSetup();
    error InvalidAmount();
    error AlreadyRequested();
    error InvalidProof();
    error AllocationExceeded();
    error NotPending();
    error TransferFailed();

    event Requested(uint256 indexed index, address indexed account, uint256 amount);
    event Executed(uint256 indexed index, address indexed account, uint256 amount);

    function request(uint256 index, uint256 amount, bytes32[] calldata proof) external;
    function execute(uint256 index) external;
    function requestInfo(uint256 index) external view returns (address account, uint128 amount, bool requested, bool executed);
    function requestedTotal() external view returns (uint256);
    function token() external view returns (address);
    function root() external view returns (bytes32);
    function allocationLimit() external view returns (uint256);
}
