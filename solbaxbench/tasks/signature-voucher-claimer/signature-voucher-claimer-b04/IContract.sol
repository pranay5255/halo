// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address recipient, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error Unauthorized();
    error BadLimit();
    error BadAmount();
    error Expired();
    error Used();
    error InvalidSignature();
    error LimitExceeded();
    error TransferFailed();
    event OperatorSet(address indexed operator);
    event LimitSet(uint256 limit);
    event Redeemed(address indexed recipient, uint256 amount, bytes32 indexed id);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function signer() external view returns (address);
    function token() external view returns (address);
    function ceiling() external view returns (uint256);
    function limit() external view returns (uint256);
    function paid() external view returns (uint256);
    function used(bytes32 id) external view returns (bool);
    function setOperator(address next) external;
    function setLimit(uint256 next) external;
    function redeem(address recipient, uint256 amount, bytes32 id, uint256 deadline, uint8 v, bytes32 r, bytes32 s) external;
}
