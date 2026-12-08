// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
}

interface IContract {
    error InvalidOrder();
    error InvalidRequest();
    error InvalidAmount();
    error InvalidToken();
    error InsufficientUnits();
    error IncorrectPayment();
    error NotBuyer();
    error InsufficientCredit();
    error TransferFailed();

    event OrderCreated(uint256 indexed orderId, address indexed seller, address indexed token, uint256 units, uint256 price);
    event FillRequested(uint256 indexed requestId, uint256 indexed orderId, address indexed buyer, uint256 units);
    event FillExecuted(uint256 indexed requestId);
    event FillCancelled(uint256 indexed requestId);
    event CreditWithdrawn(address indexed account, uint256 amount);

    function createOrder(address token, uint256 units, uint256 price) external returns (uint256);
    function requestFill(uint256 orderId, uint256 units) external payable returns (uint256);
    function executeFill(uint256 requestId) external;
    function cancelFill(uint256 requestId) external;
    function withdrawCredit(uint256 amount) external;
    function order(uint256 id) external view returns (address seller, address token, uint256 available, uint256 price);
    function request(uint256 id) external view returns (address buyer, uint256 orderId, uint256 units, bool pending);
    function creditOf(address account) external view returns (uint256);
}
