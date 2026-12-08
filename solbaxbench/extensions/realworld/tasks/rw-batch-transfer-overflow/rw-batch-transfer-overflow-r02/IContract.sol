// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroAmount();
    error ArrayLengthMismatch();
    error EmptyBatch();
    error ZeroAddressRecipient();
    error InsufficientBalance();
    error RequestNotFound();
    error NotRequestOwner();
    error RequestAlreadyExecuted();
    error RequestCancelled();

    event Transfer(address indexed from, address indexed to, uint256 value);
    event BatchRequested(uint256 indexed requestId, address indexed owner, uint256 total, uint256 count);
    event BatchExecuted(uint256 indexed requestId, address indexed owner, uint256 total);
    event BatchCancelled(uint256 indexed requestId, address indexed owner);

    function name() external view returns (string memory);
    function symbol() external view returns (string memory);
    function decimals() external view returns (uint8);
    function totalSupply() external view returns (uint256);
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function requestBatchTransfer(address[] calldata recipients, uint256[] calldata amounts) external returns (uint256 requestId);
    function executeBatchTransfer(uint256 requestId) external;
    function cancelBatchTransfer(uint256 requestId) external;
    function batchRequestCount() external view returns (uint256);
    function batchTotal(uint256 requestId) external view returns (uint256);
}
