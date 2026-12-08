// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IContract {
    error NotAdmin();
    error NotOperator();
    error ZeroAddress();
    error ZeroPrice();
    error UnpricedOrder();
    error AlreadyFilled();
    error Underfunded();
    error InsufficientBalance();
    error InsufficientTokenBalance();
    error TransferFailed();
    error TokenTransferFailed();

    event OperatorSet(address indexed previous, address indexed current);
    event OrderPriced(uint256 indexed orderId, uint256 price);
    event Filled(address indexed buyer, uint256 indexed orderId, uint256 price);
    event Withdrawn(address indexed to, uint256 amount);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    function admin() external view returns (address);
    function operator() external view returns (address);
    function setOperator(address newOperator) external;
    function setPrice(uint256 orderId, uint256 price) external;
    function priceOf(uint256 orderId) external view returns (uint256);
    function isFilled(uint256 orderId) external view returns (bool);
    function fillBatch(uint256[] calldata orderIds) external payable;
    function withdraw(address to, uint256 amount) external;
    function rescueToken(address token, address to, uint256 amount) external;
}
