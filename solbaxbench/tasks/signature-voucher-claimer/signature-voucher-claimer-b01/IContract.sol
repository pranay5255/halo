// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidSignature();
    error Expired();
    error AlreadyClaimed();
    error InsufficientContractBalance();
    error TransferFailed();
    event Claimed(address indexed recipient, uint256 amount, uint256 nonce);
    function issuer() external view returns (address);
    function nextNonce(address account) external view returns (uint256);
    function fund() external payable;
    function claim(address payable recipient, uint256 amount, uint256 nonce, uint256 deadline, bytes calldata signature) external;
}
