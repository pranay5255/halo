// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidConfiguration();
    error Unauthorized();
    error ZeroAmount();
    error TransferFailed();

    event OperatorChanged(address indexed previousOperator, address indexed nextOperator);
    event Allocated(uint256 amount, uint256 firstCredit, uint256 secondCredit);
    event Claimed(address indexed account, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function firstRecipient() external view returns (address);
    function secondRecipient() external view returns (address);
    function firstWeight() external view returns (uint256);
    function creditOf(address account) external view returns (uint256);
    function setOperator(address next) external;
    function allocate() external payable;
    function claim() external;
}
