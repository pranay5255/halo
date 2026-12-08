// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Expired();
    error NonceMismatch();
    error RequestAlreadyPending();
    error UnknownRequest();
    error InvalidSignature();
    error InsufficientContractBalance();
    error TransferFailed();

    event PayoutRequested(bytes32 indexed requestId, address indexed recipient, uint256 amount, uint256 nonce, uint256 deadline);
    event PayoutExecuted(bytes32 indexed requestId, address indexed recipient, uint256 amount, uint256 nonce);

    function issuer() external view returns (address);
    function nextNonce(address account) external view returns (uint256);
    function pendingExists(bytes32 requestId) external view returns (bool);
    function pendingRecipient(bytes32 requestId) external view returns (address);
    function pendingAmount(bytes32 requestId) external view returns (uint256);
    function pendingNonce(bytes32 requestId) external view returns (uint256);
    function pendingDeadline(bytes32 requestId) external view returns (uint256);
    function fund() external payable;
    function requestPayout(address recipient, uint256 amount, uint256 nonce, uint256 deadline) external returns (bytes32 requestId);
    function executePayout(bytes32 requestId, bytes calldata signature) external;
}
