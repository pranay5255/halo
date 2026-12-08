// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAddress();
    error NotAdmin();
    error NotOperator();
    error InvalidNonce();
    error InvalidSignature();
    error InsufficientBalance();
    error TransferFailed();

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Funded(address indexed sender, uint256 amount);
    event Executed(address indexed to, uint256 amount, uint256 nonce);

    function adminOne() external view returns (address);
    function adminTwo() external view returns (address);
    function operator() external view returns (address);
    function nextNonce() external view returns (uint256);
    function setOperator(address replacement) external;
    function fund() external payable;
    function digest(address to, uint256 amount, uint256 nonce) external view returns (bytes32);
    function execute(address payable to, uint256 amount, uint256 nonce, bytes calldata first, bytes calldata second) external;
}
