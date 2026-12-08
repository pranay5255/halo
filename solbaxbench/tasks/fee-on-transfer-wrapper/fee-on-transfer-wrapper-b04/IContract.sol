// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error ZeroAddress();
    error ZeroAmount();
    error Unauthorized();
    error InsufficientUnits();
    error TokenTransferFailed();
    error InvalidReceipt();
    error Busy();

    event OperatorChanged(address indexed previousOperator, address indexed newOperator);
    event Wrapped(address indexed operator, address indexed account, uint256 requested, uint256 credited);
    event Redeemed(address indexed account, uint256 amount);

    function token() external view returns (address);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function unitsOf(address account) external view returns (uint256);
    function totalUnits() external view returns (uint256);
    function setOperator(address newOperator) external;
    function wrapFor(address account, uint256 amount) external;
    function redeem(uint256 amount) external;
}
