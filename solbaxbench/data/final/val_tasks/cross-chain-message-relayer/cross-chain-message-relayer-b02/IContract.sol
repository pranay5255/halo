// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error DisabledDomain();
    error NonceUsed();
    error BadStatus();
    error InvalidSignature();
    event DomainConfigured(uint256 indexed domain, address signer);
    event Requested(bytes32 indexed id, uint256 indexed domain, uint256 nonce, bytes32 payload);
    event Executed(bytes32 indexed id, uint256 indexed domain, bytes32 payload);
    function owner() external view returns (address);
    function configure(uint256 domain, address signer) external;
    function signerOf(uint256 domain) external view returns (address);
    function request(uint256 domain, uint256 nonce, bytes32 payload) external returns (bytes32 id);
    function requestInfo(bytes32 id) external view returns (uint256 domain, bytes32 payload, uint8 status);
    function execute(bytes32 id, uint8 v, bytes32 r, bytes32 s) external;
    function lastPayload(uint256 domain) external view returns (bytes32);
    function executionCount(uint256 domain) external view returns (uint256);
}
