// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidSignature();
    error Expired();
    error AlreadyClaimed();
    error UnknownRequest();
    error DuplicateRequest();
    error InsufficientContractBalance();
    error TransferFailed();

    event ClaimRequested(
        bytes32 indexed requestId,
        address indexed requester,
        address indexed recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    );
    event ClaimExecuted(
        bytes32 indexed requestId,
        address indexed recipient,
        uint256 amount,
        uint256 nonce
    );

    function issuer() external view returns (address);
    function nextNonce(address account) external view returns (uint256);
    function pendingRequest(bytes32 requestId)
        external
        view
        returns (
            bool exists,
            address requester,
            address recipient,
            uint256 amount,
            uint256 nonce,
            uint256 deadline
        );
    function fund() external payable;
    function requestClaim(
        address recipient,
        uint256 amount,
        uint256 nonce,
        uint256 deadline
    ) external returns (bytes32 requestId);
    function executeClaim(bytes32 requestId, bytes calldata signature) external;
}
