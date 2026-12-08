// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

interface IContract {
    error InvalidSchedule();
    error InvalidQuantity();
    event TicketsReserved(address indexed account, uint32 units, uint256 quotedTotal);

    function unitPrice() external view returns (uint256);
    function remaining() external view returns (uint32);
    function totalQuoted() external view returns (uint256);
    function reserved(address account) external view returns (uint256);
    function reserve(uint32 units) external returns (uint256);
}
