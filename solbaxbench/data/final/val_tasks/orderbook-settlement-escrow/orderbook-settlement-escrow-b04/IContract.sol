// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidAddress();
    error Unauthorized();
    error ZeroAmount();
    error AmountTooLarge();
    error InsufficientCredit();
    error UnknownOrder();
    error InsufficientReserve();
    error TransferFailed();

    event OperatorChanged(address indexed operator);
    event Deposited(address indexed account, uint256 amount);
    event OrderOpened(uint256 indexed id, address indexed buyer, address indexed seller, uint64 amount);
    event Settled(uint256 indexed id, address indexed seller, uint64 amount);
    event Cancelled(uint256 indexed id, address indexed buyer, uint64 amount);
    event Withdrawn(address indexed account, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function setOperator(address next) external;
    function deposit() external payable;
    function creditOf(address account) external view returns (uint256);
    function openOrder(address seller, uint256 amount) external returns (uint256);
    function order(uint256 id) external view returns (address buyer, address seller, uint64 remaining);
    function settle(uint256 id, uint256 amount) external;
    function cancel(uint256 id) external;
    function withdraw(uint256 amount) external;
}
