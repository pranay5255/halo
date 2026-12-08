// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error Expired();
    error InvalidSignature();
    error WrongNonce();
    error AlreadyStaged();
    error NotStaged();
    error AlreadyExecuted();
    error TransferFailed();

    event Staged(bytes32 indexed requestId, address indexed from, address indexed to, uint256 amount, uint256 nonce);
    event Executed(bytes32 indexed requestId, address indexed from, address indexed to, uint256 amount, uint256 nonce);

    function token() external view returns (address);
    function nextNonce(address from) external view returns (uint256);
    function isStaged(bytes32 requestId) external view returns (bool);
    function isExecuted(bytes32 requestId) external view returns (bool);
    function requestIdOf(address from, address to, uint256 amount, uint256 nonce, uint256 deadline) external view returns (bytes32);
    function stage(address from, address to, uint256 amount, uint256 nonce, uint256 deadline, bytes calldata signature) external;
    function execute(address from, address to, uint256 amount, uint256 nonce, uint256 deadline) external;
}
