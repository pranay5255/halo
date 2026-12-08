// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidAddress();
    error InvalidAmount();
    error Expired();
    error PendingExists();
    error NonceUsed();
    error CapExceeded();
    error InvalidSignature();
    error NoPending();
    error TransferFailed();
    event Requested(address indexed account, uint256 amount, uint256 indexed nonce);
    event Executed(address indexed account, uint256 amount);
    function token() external view returns (address);
    function issuer() external view returns (address);
    function cap() external view returns (uint256);
    function allocated() external view returns (uint256);
    function pending(address account) external view returns (uint256);
    function used(address account, uint256 nonce) external view returns (bool);
    function request(address account, uint256 amount, uint256 nonce, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external;
    function execute(address account) external;
}
