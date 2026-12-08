// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error LengthMismatch();
    error Expired();
    error AlreadyUsedNonce();
    error InvalidSignature();
    error InsufficientContractBalance();
    error TransferFailed();

    event EntryExecuted(address indexed recipient, uint256 amount, uint256 nonce);
    event BatchExecuted(uint256 count);

    function signer() external view returns (address);
    function nextNonce(address account) external view returns (uint256);
    function fund() external payable;
    function executeBatch(
        address[] calldata recipients,
        uint256[] calldata amounts,
        uint256[] calldata nonces,
        uint256[] calldata deadlines,
        bytes[] calldata signatures
    ) external;
}
