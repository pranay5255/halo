// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error InvalidSignature();
    error Expired();
    error NonceUsed();
    error LengthMismatch();
    error AllocationExceeded();
    error InsufficientTokenBalance();
    error TokenTransferFailed();

    event BatchEntryClaimed(address indexed recipient, uint256 amount, uint256 nonce);

    function token() external view returns (address);
    function issuer() external view returns (address);
    function allocationCap() external view returns (uint256);
    function totalClaimed() external view returns (uint256);
    function nextNonce(address account) external view returns (uint256);
    function fund(uint256 amount) external;
    function claimBatch(
        address[] calldata recipients,
        uint256[] calldata amounts,
        uint256[] calldata nonces,
        uint256[] calldata deadlines,
        bytes[] calldata signatures
    ) external;
}
