// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidAddress();
    error InvalidAmount();
    error NotAdmin();
    error NotOperator();
    error Expired();
    error Used();
    error LimitExceeded();
    error InvalidSignature();
    error TransferFailed();
    event OperatorSet(address indexed account);
    event SignerSet(address indexed account);
    event Claimed(address indexed account, uint256 indexed nonce, uint256 amount);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function signer() external view returns (address);
    function token() external view returns (address);
    function limit() external view returns (uint256);
    function distributed() external view returns (uint256);
    function used(address account, uint256 nonce) external view returns (bool);
    function setOperator(address account) external;
    function setSigner(address account) external;
    function claim(uint256 amount, uint256 nonce, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external;
}
