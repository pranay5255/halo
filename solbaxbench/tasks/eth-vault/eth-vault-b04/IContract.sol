// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error Unauthorized();
    error ZeroAddress();
    error ZeroAmount();
    error InsufficientCredit();
    error InsufficientAllowance();
    error TransferFailed();

    event OperatorSet(address indexed operator);
    event Deposited(address indexed account, uint256 amount);
    event AllowanceSet(address indexed account, uint256 amount);
    event Withdrawn(address indexed account, address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function setOperator(address next) external;
    function deposit() external payable;
    function setAllowance(address account, uint256 amount) external;
    function creditOf(address account) external view returns (uint256);
    function allowanceOf(address account) external view returns (uint256);
    function totalCredits() external view returns (uint256);
    function withdraw(uint256 amount, address payable recipient) external;
}
