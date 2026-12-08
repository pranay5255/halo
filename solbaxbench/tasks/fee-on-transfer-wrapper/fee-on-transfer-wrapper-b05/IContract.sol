// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function balanceOf(address account) external view returns (uint256);
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidAddress();
    error Unauthorized();
    error InvalidAmount();
    error InsufficientUnits();
    error TransferFailed();
    error DepositsClosed();
    error Busy();
    event OperatorSet(address indexed operator);
    event DepositsSet(bool open);
    event Deposited(address indexed account, uint256 received, uint256 units);
    event Redeemed(address indexed account, uint256 assets, uint256 units);
    function asset() external view returns (address);
    function admin() external view returns (address);
    function operator() external view returns (address);
    function depositsOpen() external view returns (bool);
    function totalUnits() external view returns (uint256);
    function unitsOf(address account) external view returns (uint256);
    function setOperator(address next) external;
    function setDepositsOpen(bool open) external;
    function deposit(uint256 amount) external;
    function redeem(uint256 assets) external;
}
