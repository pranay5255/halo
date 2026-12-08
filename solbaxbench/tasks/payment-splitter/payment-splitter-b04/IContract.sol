// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidOperator();
    error InvalidRecipients();
    error InvalidIndex();
    error Unauthorized();
    error ZeroAmount();
    error PaymentFailed();

    event Deposited(address indexed sender, uint256 amount);
    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Paid(uint256 indexed index, address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function recipient(uint256 index) external view returns (address);
    function credit(uint256 index) external view returns (uint256);
    function deposit() external payable;
    function setOperator(address next) external;
    function pay(uint256 index) external;
}
