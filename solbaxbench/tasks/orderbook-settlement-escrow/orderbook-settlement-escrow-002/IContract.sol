// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error OwnerRequired();
    error InvalidOrder();
    error InvalidFill();
    event OrderOpened(uint8 indexed orderId, uint32 quantity, uint32 price);
    event FillRecorded(uint8 indexed orderId, uint32 quantity, uint256 cost);
    event OrderClosed(uint8 indexed orderId, uint32 unitsReturned);
    function credits(address member) external view returns (uint256);
    function remaining(uint8 orderId) external view returns (uint32);
    function proceeds(uint8 orderId) external view returns (uint256);
    function returned(uint8 orderId) external view returns (uint32);
    function deposit(uint64 amount) external;
    function open(uint8 orderId, uint32 quantity, uint32 price) external;
    function fill(uint8 orderId, uint32 quantity) external;
    function cancel(uint8 orderId) external returns (uint32);
}
