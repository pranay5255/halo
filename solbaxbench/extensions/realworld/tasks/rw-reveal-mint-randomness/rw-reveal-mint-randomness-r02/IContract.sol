// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error ZeroCommitment();
    error RequestNotFound();
    error RequestAlreadyExecuted();
    error NotRequestOwner();
    error CommitmentMismatch();

    event MintRequested(uint256 indexed requestId, address indexed minter, bytes32 commitment);
    event MintExecuted(uint256 indexed requestId, address indexed minter, uint8 tier);

    function requestMint(bytes32 commitment) external returns (uint256 requestId);
    function executeMint(uint256 requestId, uint256 salt) external returns (uint8 tier);
    function previewTier(uint256 requestId, uint256 salt) external view returns (uint8 tier);
    function pendingCommitment(uint256 requestId) external view returns (bytes32);
    function isExecuted(uint256 requestId) external view returns (bool);
    function mintedTier(uint256 requestId) external view returns (uint8);
    function nextRequestId() external view returns (uint256);
}
