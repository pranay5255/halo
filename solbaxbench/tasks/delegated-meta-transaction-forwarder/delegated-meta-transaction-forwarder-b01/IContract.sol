// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAddress();
    error InvalidNonce();
    error InvalidSignature();
    error MissingRequest();
    error NotExecutor();
    error DataMismatch();
    error CallFailed();
    event Requested(address indexed signer, uint256 indexed id, address indexed executor, address target, bytes32 dataHash);
    event Executed(address indexed signer, uint256 indexed id, address indexed executor);
    function nonce(address signer) external view returns (uint256);
    function pending(address signer, uint256 id) external view returns (address target, address executor, bytes32 dataHash);
    function digest(address signer, address target, address executor, bytes32 dataHash, uint256 id) external view returns (bytes32);
    function submit(address signer, address target, address executor, bytes32 dataHash, uint256 id, uint8 v, bytes32 r, bytes32 s) external;
    function execute(address signer, uint256 id, bytes calldata data) external returns (bytes memory);
}
