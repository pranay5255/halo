// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20Dispatch {
    function transfer(address recipient, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidToken();
    error Unauthorized();
    error InvalidRecipient();
    error ZeroAmount();
    error InsufficientAllowance();
    error TransferFailed();

    event OperatorSet(address indexed account);
    event AllowanceSet(uint256 amount);
    event Disbursed(address indexed recipient, uint256 amount);

    function admin() external view returns (address);
    function token() external view returns (address);
    function operator() external view returns (address);
    function allowance() external view returns (uint256);
    function setOperator(address account) external;
    function setAllowance(uint256 amount) external;
    function disburse(address recipient, uint256 amount) external;
}
