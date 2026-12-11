// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    struct Message {
        uint32 sourceDomain;
        uint64 nonce;
        address recipient;
        uint256 amount;
        bytes payload;
        bytes signature;
    }

    error Unauthorized();
    error ZeroAddress();
    error EmptyBatch();
    error BatchTooLarge();
    error UnknownDomain(uint32 sourceDomain);
    error InvalidSignature();
    error NonceAlreadyUsed(uint32 sourceDomain, uint64 nonce);
    error IncorrectValue(uint256 expected, uint256 provided);
    error PushFailed(uint256 index);
    error NothingToWithdraw();
    error TransferFailed();

    event DomainVerifierSet(uint32 indexed sourceDomain, address indexed verifier);
    event MessageRelayed(uint256 indexed index, uint32 indexed sourceDomain, uint64 indexed nonce, address recipient, uint256 amount);
    event DeliveryFailed(uint256 indexed index, address indexed recipient, uint256 amount);
    event PendingWithdrawn(address indexed account, uint256 amount);

    function setDomainVerifier(uint32 sourceDomain, address verifier) external;
    function relayBatch(Message[] calldata messages) external payable;
    function withdrawPending() external;
    function owner() external view returns (address);
    function verifierOf(uint32 sourceDomain) external view returns (address);
    function isNonceUsed(uint32 sourceDomain, uint64 nonce) external view returns (bool);
    function pendingOf(address account) external view returns (uint256);
    function maxBatchSize() external view returns (uint256);
}
