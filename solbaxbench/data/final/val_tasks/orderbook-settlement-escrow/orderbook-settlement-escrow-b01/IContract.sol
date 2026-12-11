// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidOrder();
    error UnknownOrder();
    error NotSeller();
    error PendingFill();
    error InvalidAmount();
    error NoPendingFill();
    error TransferFailed();

    event OrderOpened(uint256 indexed id, address indexed buyer, address indexed seller, uint256 amount);
    event FillRequested(uint256 indexed id, uint256 amount);
    event FillExecuted(uint256 indexed id, uint256 amount);

    function openOrder(address seller) external payable returns (uint256 id);
    function requestFill(uint256 id, uint256 amount) external;
    function executeFill(uint256 id) external;
    function orderInfo(uint256 id) external view returns (address buyer, address seller, uint256 remaining, uint256 pending);
}
