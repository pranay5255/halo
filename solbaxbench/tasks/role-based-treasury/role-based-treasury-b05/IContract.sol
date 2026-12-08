// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error NotAdministrator();
    error NotOperator();
    error ZeroRecipient();
    error ZeroAmount();
    error AllowanceExceeded();
    error InsufficientBalance();
    error TransferFailed();

    event Deposited(address indexed sender, uint256 amount);
    event OperatorAppointed(address indexed account);
    event AllowanceSet(address indexed recipient, uint256 amount);
    event Paid(address indexed recipient, uint256 amount);

    function administrator() external view returns (address);
    function operator() external view returns (address);
    function allowanceOf(address recipient) external view returns (uint256);
    function balance() external view returns (uint256);
    function deposit() external payable;
    function appoint(address account) external;
    function setAllowance(address recipient, uint256 amount) external;
    function pay(address payable recipient, uint256 amount) external;
}
