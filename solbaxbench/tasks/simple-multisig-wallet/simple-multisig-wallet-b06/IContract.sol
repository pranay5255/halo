// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error BadThreshold();
    error ZeroAddressSigner();
    error DuplicateSigner();
    error LengthMismatch();
    error Expired();
    error NonceAlreadyUsed();
    error WrongApprovalCount();
    error InvalidApproval();
    error CallFailed(uint256 index);

    event Funded(address indexed sender, uint256 amount);
    event EntryExecuted(uint256 indexed index, address indexed target, uint256 value, bytes payload);
    event BatchExecuted(uint256 indexed batchNonce, address indexed executor);

    function signerCount() external view returns (uint256);
    function threshold() external view returns (uint256);
    function isSigner(address account) external view returns (bool);
    function nonceConsumed(uint256 batchNonce) external view returns (bool);
    function fund() external payable;
    function executeBatch(
        address[] calldata targets,
        uint256[] calldata values,
        bytes[] calldata payloads,
        uint256 batchNonce,
        uint256 deadline,
        bytes[] calldata signatures
    ) external;
}
