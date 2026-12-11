// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidAddress();
    error ZeroAmount();
    error InsufficientBalance();
    error TransferFailed();
    error InvalidOrder();
    error NotOwner();
    error InvalidPrice();
    error QuoteLimit();

    event Deposited(address indexed account, bool isBase, uint256 amount);
    event Withdrawn(address indexed account, bool isBase, uint256 amount);
    event Opened(uint256 indexed id, address indexed owner, uint256 amount);
    event Cancelled(uint256 indexed id, uint256 amount);
    event Filled(uint256 indexed id, address indexed buyer, uint256 baseAmount, uint256 quoteAmount);

    function deposit(bool isBase, uint256 amount) external;
    function withdraw(bool isBase, uint256 amount) external;
    function openOrder(uint256 amount) external returns (uint256 id);
    function cancelOrder(uint256 id) external;
    function fillOrder(uint256 id, uint256 amount, uint256 maxQuote) external;
    function balanceOf(address account, bool isBase) external view returns (uint256);
    function order(uint256 id) external view returns (address owner, uint256 remaining);
    function nextOrderId() external view returns (uint256);
}
