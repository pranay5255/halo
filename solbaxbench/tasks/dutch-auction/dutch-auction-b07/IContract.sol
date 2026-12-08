// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IOutputToken {
    function transfer(address recipient, uint256 amount) external returns (bool);
}

interface IPriceFeed {
    function price() external view returns (uint256);
}

interface IContract {
    error InvalidConfig();
    error InvalidPrice();
    error SaleClosed();
    error InvalidQuantity();
    error InsufficientPayment();
    error TransferFailed();
    error NotSeller();
    error NothingToWithdraw();
    event Bought(address indexed buyer, uint256 quantity, uint256 cost, uint256 refund);
    event ProceedsWithdrawn(uint256 amount);
    function unitPrice() external view returns (uint256);
    function remaining() external view returns (uint256);
    function proceeds() external view returns (uint256);
    function buy(uint256 quantity) external payable;
    function withdrawProceeds() external;
}
